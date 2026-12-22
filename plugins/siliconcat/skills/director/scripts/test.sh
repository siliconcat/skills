#!/usr/bin/env bash
# Self-test for req, director-audit, director-retro, the hooks and hc-worker, in a throwaway git repo.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
unset CLAUDE_CODE_SESSION_ID HC_TERMINAL_ID HERDR_ENV HERDR_PANE_ID  # the suite may itself run in a Herdr terminal
T=$(mktemp -d); trap 'rm -rf "${T:?}"' EXIT
export CLAUDE_CONFIG_DIR=$T/claude  # owner states read session transcripts from here, not the user's
cd "$T"; git init -q .
req() { "$HERE/req" "$@"; }
fail() { echo "FAIL: $*"; exit 1; }
has() { grep -qF -- "$2" "$1" || fail "$1 lacks: $2"; }

mkdir -p .claude/agents
printf -- '---\nname: builder\n---\n\nEmoji: 🔨\n' > .claude/agents/builder.md
printf -- '---\nname: verifier\n---\n\nEmoji: 🔨\n' > .claude/agents/verifier.md
printf '# Director\n' > DIRECTOR.md
mkdir -p .codex/agents
printf 'name = "verifier"\n' > .codex/agents/verifier.toml
printf '{ "hooks": {} }\n' > .codex/hooks.json

req init > /dev/null
git check-ignore -q DIRECTOR.md || fail "DIRECTOR.md not excluded"
git check-ignore -q .claude/agents/builder.md || fail "role file not excluded"
git check-ignore -q .codex/agents/verifier.toml || fail "Codex role file not excluded"
git check-ignore -q .codex/hooks.json || fail "Codex hooks not excluded"
[[ $(git status --porcelain) == "" ]] || fail "init left untracked files: $(git status --porcelain)"
req init > /dev/null
[[ $(grep -c '^/DIRECTOR.md$' .git/info/exclude) == 1 ]] || fail "init not idempotent"

id=$(printf 'Create a card for the "lang" bug & link $HOME\nsecond line' | req new --mission names)
[[ $id == R-0001 ]] || fail "first id was $id"
f=director/requests/open/R-0001.md
has "$f" 'Create a card for the "lang" bug & link $HOME'
has "$f" 'mission: names'
[[ $(echo two | req new) == R-0002 ]] || fail "second id"

printf 'also PT\nand ES' | req add R-0001 > /dev/null
has "$f" "- $(date +%F): also PT"
has "$f" '  and ES'
req worker R-0001 tracker builder > /dev/null
req worker R-0001 tracker > /dev/null
has "$f" 'workers: [tracker, builder]'
req receipt R-0001 https://example.com/a https://example.com/a > /dev/null
[[ $(grep -c '^- https://example.com/a$' "$f") == 1 ]] || fail "receipt duplicated"
awk '/^## Receipts$/{r=1} END{exit !r}' "$f" || fail "receipts section lost"

req status R-0001 in-flight > /dev/null
has "$f" 'status: in-flight'
out=$(req status R-0001 done "x" 2>&1 || true)
grep -q "live workers: tracker builder" <<< "$out" || fail "done with live workers accepted: $out"
[[ -f $f ]] || fail "refused close still moved the request"
req worker R-0001 --retire nobody 2>/dev/null && fail "retired a non-worker"
req worker R-0002 builder > /dev/null
req worker R-0001 --retire tracker builder | grep -q 'builder is still live on R-0002' || fail "retire missed builder live elsewhere"
has "$f" 'retired: [tracker, builder]'
# requests written before retired: existed get the key added
perl -ni -e 'print unless /^retired:/' director/requests/open/R-0002.md
req worker R-0002 --retire builder > /dev/null
has director/requests/open/R-0002.md 'retired: [builder]'
# server: retire closes the worker's pane (this session's newest row), skips another session's and a live-elsewhere worker
mkdir -p "$T/rbin"; printf '#!/bin/sh\necho "$@" >> "%s/rherdr.log"\ncase "$3" in w9:gone) echo "{\\"error\\":{\\"code\\":\\"pane_not_found\\"}}"; exit 1;; w9:bad) echo boom >&2; exit 1;; esac\n' "$T" > "$T/rbin/herdr"; chmod +x "$T/rbin/herdr"
mkdir -p director; printf 't\tsrv\tbuilder\t/x\ts1\tw9:old\tsess-me\nt\tsrv\tbuilder\t/x\ts2\tw9:new\tsess-me\nt\tsrv\tbuilder\t/x\ts3\tw9:other\tsess-other\nt\tgone\tbuilder\t/x\ts4\tw9:gone\tsess-me\nt\tbad\tbuilder\t/x\ts5\tw9:bad\tsess-me\nt\tfor\tbuilder\t/x\ts6\tw9:foreign\tsess-other\n' >> director/workers.tsv
req worker R-0001 srv gone bad for > /dev/null
out=$(HERDR_ENV=1 CLAUDE_CODE_SESSION_ID=sess-me PATH=$T/rbin:$PATH req worker R-0001 --retire srv gone bad for 2>"$T/rerr")
grep -q 'closed srv (w9:new)' <<< "$out" || fail "server retire did not close the newest own pane: $out"
grep -q 'gone (w9:gone) was already closed' <<< "$out" || fail "gone pane not reported: $out"
grep -q 'warning: could not close bad' "$T/rerr" || fail "failed close did not warn"
grep -q 'w9:old\|w9:other\|w9:foreign' "$T/rherdr.log" && fail "closed a pane that is not ours or not the newest: $(cat "$T/rherdr.log")"
grep -q 'for' <<< "$(grep closed <<< "$out")" && fail "closed a worker of another session"
has "$f" 'retired: [tracker, builder, srv, gone, bad, for]'
req status R-0001 done "Card PROJ-1 created" > /dev/null
[[ -f director/requests/closed/R-0001.md && ! -f $f ]] || fail "done did not move to closed"
has director/requests/closed/R-0001.md "$(date +%F): Card PROJ-1 created"
req status R-0001 open > /dev/null
[[ -f $f ]] || fail "reopen did not move back"
req status R-0001 bogus 2>/dev/null && fail "bad status accepted"
echo x | req add R-9999 2>/dev/null && fail "missing id accepted"
req new < /dev/null 2>/dev/null && fail "empty request accepted"

[[ $(req open | wc -l) -eq 2 ]] || fail "open should list 2"
req check R-0001 | grep -q 'not checked' || fail "check of plain url"

out=$(req lint || true)
grep -q 'shares 🔨' <<< "$out" || fail "lint missed duplicate emoji: $out"
grep -q 'builder.md has no model:' <<< "$out" || fail "lint missed missing model: $out"
grep -q 'builder.md has no tools: line' <<< "$out" || fail "lint missed missing tools: $out"
printf -- '---\nname: builder\nmodel: haiku\ntools: Read, Bash, Agent\n---\n\nEmoji: 🔨\n' > .claude/agents/builder.md
out=$(req lint || true)
grep -q 'builder.md has no model:' <<< "$out" && fail "lint flagged a role that has model: $out"
grep -q 'builder.md has no tools:' <<< "$out" && fail "lint flagged a role that has tools: $out"
grep -q 'note: builder.md can spawn' <<< "$out" || fail "lint missed Agent in tools: $out"
grep -q "builder.md has no maxTurns:" <<< "$out" || fail "lint missed maxTurns: $out"
grep -q "builder.md has no report-check" <<< "$out" || fail "lint missed report hook: $out"
printf -- "---\nname: builder\nmodel: haiku\ntools: Read, mcp__savvy-progress__step\nmaxTurns: 80\nhooks:\n  Stop:\n    - hooks:\n        - type: command\n          command: report-check\n---\n\nEmoji: 🔨\n- End the report with \"Next time:\" and one line.\n" > .claude/agents/builder.md
out=$(req lint || true)
grep "builder.md" <<< "$out" | grep -qv "shares" && fail "lint flagged a role that matches the template: $out"
for i in $(seq 1 101); do echo "line" >> DIRECTOR.md; done
if req lint > /dev/null; then fail "lint should exit non-zero on warnings"; fi
out=$(req lint || true)
grep -q 'budget 100' <<< "$out" || fail "lint missed ledger size: $out"

grep -q 'live workers' <<< "$out" && fail "lint flagged live workers too early: $out"
id=$(echo forced | req new); req worker "$id" builder > /dev/null
req status "$id" done --force "closed anyway" > /dev/null || fail "--force did not close"
has "director/requests/closed/$id.md" "$(date +%F): closed anyway"
printf -- '---\nid: R-0098\nstatus: done\nworkers: [old]\n---\n' > director/requests/closed/R-0098.md
# standing approvals scoped only to closed requests, or past their "until:" date; and the byte budget
cp DIRECTOR.md "$T/ledger.bak"; sid=$(echo "still open" | req new)
cat > DIRECTOR.md <<EOF
## Standing approvals
- Merge freely — scope: R-0098 — until: R-0098 closes (2026-11-01)
- Deploy at night — scope: night of 1-2 Jan — until: 2020-01-01 (2019-12-01)
- Keep going — scope: $sid, R-0098 — until: $sid closes (2026-11-01)
- Publish Artifacts — scope: this workspace — until: the user revokes it (2020-01-01)
## Missions
- old — scope: R-0098
EOF
out=$(req lint || true)
grep -qF 'DIRECTOR.md:2: a standing approval scoped to closed R-0098: drop it' <<< "$out" || fail "lint missed an approval for a closed request: $out"
grep -qF 'DIRECTOR.md:3: a standing approval ran until 2020-01-01' <<< "$out" || fail "lint missed a lapsed approval: $out"
grep -qE 'DIRECTOR.md:(4|5|7):' <<< "$out" && fail "lint flagged a current approval or a mission: $out"
grep -q 'bytes (budget' <<< "$out" && fail "lint flagged a small DIRECTOR.md's size"
head -c 10300 /dev/zero | tr '\0' x >> DIRECTOR.md
out=$(req lint || true); grep -qE 'DIRECTOR.md is [0-9]+ bytes \(budget 10 KB\)' <<< "$out" || fail "lint missed DIRECTOR.md over 10 KB: $out"
cp "$T/ledger.bak" DIRECTOR.md; req status "$sid" dropped "test" > /dev/null
id2=$(echo stale | req new); req worker "$id2" investigator > /dev/null
touch -t 202601010000 "director/requests/open/$id2.md"
out=$(req lint || true)
grep -q "$id is closed with live workers: builder" <<< "$out" || fail "lint missed forced close: $out"
grep -q 'R-0098' <<< "$out" && fail "lint flagged a pre-retirement closed request: $out"
grep -q "$id2 untouched for over a day with live workers: investigator" <<< "$out" || fail "lint missed stale live workers: $out"

req rework "$id" builder-2 "verify failed: missing test" > /dev/null
req rework "$id" builder "user: wrong branch" > /dev/null
req rework "$id" builder-nat-keepalive "verify failed" > /dev/null
has "director/requests/closed/$id.md" "rework (builder-2): verify failed: missing test"
out=$(req stats)
grep -q 'without rework: [0-9]*, rework rounds: 3' <<< "$out" || fail "stats totals: $out"
grep -qE '^  builder +3$' <<< "$out" || fail "stats by role: $out"

# asks: what the director waits on from the user
aid=$(echo "asks test - [ ] not an ask" | req new)
req ask "$aid" "approve merging #96" > /dev/null
out=$(req asks)
grep -qE "^$aid	[0-9T:Z-]+	approve merging #96	open\$" <<< "$out" || fail "asks output: $out"
perl -pi -e 's/^- \[ \] \d{4}-\S+/- [ ] 2020-01-01T00:00Z:/' "director/requests/open/$aid.md"
out=$(req lint 2>/dev/null || true)
grep -q "$aid has waited on the user since 2020-01-01T00:00Z: approve merging #96\$" <<< "$out" || fail "lint missed an old ask: $out"
req ask "$aid" --done > /dev/null
[[ -z $(req asks) ]] || fail "ask still open after --done"
printf -- '- [ ] 2020-01-01T00:00Z: an old line\n' >> "director/requests/open/$aid.md"
grep -qE "^$aid	2020-01-01T00:00Z	an old line	open\$" <<< "$(req asks)" || fail "an old ask line does not read as open"
req ask "$aid" "merge #97?" --yes-no > /dev/null
out=$(req asks)
grep -qE "^$aid	[0-9T:Z-]+	merge #97\?	yes-no\$" <<< "$out" || fail "yes-no ask output: $out"
req ask "$aid" --yes-no "flag first" > /dev/null
grep -qE "^$aid	[0-9T:Z-]+	flag first	yes-no\$" <<< "$(req asks)" || fail "--yes-no before the text was not read as the flag"
before=$(req asks | wc -l)
req ask "$aid" "typo" --yes_no > /dev/null 2>&1 && fail "an unknown flag after the text was accepted"
req ask "$aid" --bogus > /dev/null 2>&1 && fail "an unknown flag as the text was accepted"
req ask "$aid" "two" "texts" > /dev/null 2>&1 && fail "two texts were accepted"
[[ $(req asks | wc -l) == "$before" ]] || fail "a refused ask was stored"
long=$(printf 'x%.0s' $(seq 101))
req ask "$aid" "$long" --yes-no > /dev/null 2>&1 && fail "a yes-no ask over 100 characters was accepted"
req ask "$aid" "${long:1}" --yes-no > /dev/null 2>&1 || fail "a 100 character yes-no ask was refused"
req ask "$aid" "$long$long" > /dev/null 2>&1 || fail "a long open ask was refused"
req ask "$aid" "second ask" > /dev/null
[[ $(req asks | grep -c "	open\$") == 3 ]] || fail "a plain ask is not open-ended"
# --done N or TEXT closes one ask; bare --done closes all; a miss is refused
req ask "$aid" --done 9 > /dev/null 2>&1 && fail "--done with a number past the last ask was accepted"
req ask "$aid" --done "no such ask" > /dev/null 2>&1 && fail "--done with unknown text was accepted"
req ask "$aid" --done "second ask" --yes-no > /dev/null 2>&1 && fail "--done with --yes-no was accepted"
n0=$(req asks | wc -l)
req ask "$aid" --done "second ask" > /dev/null || fail "--done TEXT refused"
(( $(req asks | wc -l) == n0 - 1 )) || fail "--done TEXT did not close exactly one ask"
req asks | grep -q "second ask" && fail "--done TEXT closed another ask"
first=$(req asks | head -1 | cut -f3)
req ask "$aid" --done 1 > /dev/null || fail "--done 1 refused"
req asks | grep -qF "$first" && fail "--done 1 did not close the first ask"
(( $(req asks | wc -l) == n0 - 2 )) || fail "--done N closed more than one ask"
req ask "$aid" "last" > /dev/null
req ask "$aid" --done > /dev/null
[[ -z $(req asks) ]] || fail "bare --done left an ask open"
req ask "$aid" "kept for closing" > /dev/null
req status "$aid" dropped "test" > /dev/null
[[ -z $(req asks) ]] || fail "closing left an ask open"
grep -q "^asks test - \[ \] not an ask\$" "director/requests/closed/$aid.md" || fail "closing touched request text"

[[ ! -d director/requests/.lock ]] || fail "lock left behind"

# owners: req new records the session that made the request; req open says whose it is; req adopt takes one over
oid=$(echo "no session" | req new); of=director/requests/open/$oid.md
grep -q '^owner:' "$of" && fail "req new recorded an owner with no session id"
[[ $(req open | grep "^$oid" | grep -c unowned) == 1 ]] || fail "open did not mark a request with no owner as unowned: $(req open)"
oid=$(echo "mine" | CLAUDE_CODE_SESSION_ID=sess-aaaaaaaa-1 req new); of=director/requests/open/$oid.md
has "$of" 'owner: sess-aaaaaaaa-1'
[[ $(sed -n '2,8p' "$of" | grep -c '^---$') == 0 ]] || fail "owner line landed outside the front matter"
[[ $(CLAUDE_CODE_SESSION_ID=sess-aaaaaaaa-1 req open | grep "^$oid" | grep -c ' mine ') == 1 ]] || fail "open did not mark the owner's request as mine"
[[ $(CLAUDE_CODE_SESSION_ID=sess-bbbbbbbb-2 req open | grep "^$oid" | grep -c 'other:sess-aaa') == 1 ]] || fail "open did not mark another session's request as other"
[[ $(req check "$oid" | head -1 | grep -c 'other:sess-aaa') == 1 ]] || fail "check does not show the owner"
req adopt "$oid" 2>/dev/null && fail "adopt worked with no session id"
# another session's request is refused, with the owner named, unless forced; status behaves the same way
out=$(CLAUDE_CODE_SESSION_ID=sess-bbbbbbbb-2 req adopt "$oid" 2>&1) && fail "adopt took another session's request without --force"
grep -q "belongs to session sess-aaa" <<< "$out" && grep -q "user's word" <<< "$out" || fail "adopt refusal: $out"
has "$of" 'owner: sess-aaaaaaaa-1'
out=$(CLAUDE_CODE_SESSION_ID=sess-bbbbbbbb-2 req status "$oid" in-flight 2>&1) && fail "status changed another session's request without --force"
grep -q "belongs to session sess-aaa" <<< "$out" || fail "status refusal: $out"
has "$of" 'status: open'
req status "$oid" in-flight 2>/dev/null && fail "status changed an owned request with no session id"
CLAUDE_CODE_SESSION_ID=sess-aaaaaaaa-1 req status "$oid" in-flight > /dev/null || fail "status refused the owner"
has "$of" 'status: in-flight'
CLAUDE_CODE_SESSION_ID=sess-bbbbbbbb-2 req status "$oid" open --force > /dev/null || fail "status --force refused"
has "$of" 'status: open'
out=$(CLAUDE_CODE_SESSION_ID=sess-bbbbbbbb-2 req adopt "$oid" --force) || fail "adopt --force failed"
grep -q "adopted (was sess-aaaaaaaa-1)" <<< "$out" || fail "adopt output: $out"
has "$of" 'owner: sess-bbbbbbbb-2'
[[ $(grep -c '^owner:' "$of") == 1 ]] || fail "adopt duplicated the owner line"
# a request made before owners existed is adoptable, and stays in its sections
perl -ni -e 'print unless /^owner:/' "$of"
out=$(CLAUDE_CODE_SESSION_ID=sess-cccccccc-3 req adopt "$oid"); grep -q "was unowned" <<< "$out" || fail "adopt of an old request: $out"
has "$of" 'owner: sess-cccccccc-3'
# an unowned request: status and adopt need no --force
uid=$(echo "old" | req new); of2=director/requests/open/$uid.md
CLAUDE_CODE_SESSION_ID=sess-bbbbbbbb-2 req status "$uid" in-flight > /dev/null || fail "status refused an unowned request"
CLAUDE_CODE_SESSION_ID=sess-bbbbbbbb-2 req adopt "$uid" > /dev/null || fail "adopt refused an unowned request"
req status "$uid" dropped --force "test" > /dev/null
awk '/^## Receipts$/{r=1} END{exit !r}' "$of" || fail "adopt damaged the request"
CLAUDE_CODE_SESSION_ID=sess-cccccccc-3 req status "$oid" dropped "test" > /dev/null
CLAUDE_CODE_SESSION_ID=sess-dddddddd-4 req adopt "$oid" 2>/dev/null && fail "adopt took over a closed request"
CLAUDE_CODE_SESSION_ID=sess-dddddddd-4 req adopt R-9999 2>/dev/null && fail "adopt took a missing request"
rid=$(echo "retro" | req new --retro --mission m9); has "director/requests/open/$rid.md" 'kind: retro'; has "director/requests/open/$rid.md" 'mission: m9'
echo x | req new --bogus 2>/dev/null && fail "req new accepted an unknown flag"
req status "$rid" dropped "test" > /dev/null

# whether a request's owner is live, idle, ended or gone (orphaned), and where it runs, read from the running sessions
L=$T/live; S=$CLAUDE_CONFIG_DIR/sessions; P=$CLAUDE_CONFIG_DIR/projects/-proj; mkdir -p "$L/bin" "$S" "$P"
sleep 600 > /dev/null 2>&1 & P1=$!; sleep 600 > /dev/null 2>&1 & P2=$!
pstart() { TZ=UTC LC_ALL=C ps -o lstart= -p "$1" | sed 's/ *$//'; }
# a registry entry, as Claude Code writes it: pid, session id, status, statusUpdatedAt (ms, so many seconds ago), procStart
reg() { printf '{"pid":%s,"sessionId":"%s","status":"%s","statusUpdatedAt":%s,"procStart":"%s","name":"x"}\n' "$1" "$2" "$3" "$(( ($(date +%s) - $4) * 1000 ))" "${5:-}" > "$S/$1.json"; }
reg $$ sess-viewer busy 0
reg "$P1" sess-busy busy 30 "$(pstart "$P1")"
reg "$P2" sess-idle idle 18000 "$(pstart "$P2")"
reg 99999 sess-dead idle 60   # pid not running
printf '{"pid":%s,"sessionId":"sess-reused","status":"busy","statusUpdatedAt":1,"procStart":"Mon Jan  1 00:00:00 2001"}\n' "$P1" > "$S/x$P1.json"
# a fake hc: t7 runs the idle session, t8 a shell
cat > "$L/bin/hc" <<EOF
#!/bin/sh
case \$1 in
  get) [ "\$2" = t7 ] && echo '{"address":"t7","pid":1,"foreground":{"pid":$P2},"labels":{"where":"Copilot / 1"}}' ;;
  ls) echo '{"terminals":[{"address":"t7","agent":"claude-code","state":"live"},{"address":"t8","agent":"zsh","state":"live"}]}' ;;
esac
exit 0
EOF
chmod +x "$L/bin/hc"
NOHC=$(tr : '\n' <<< "$PATH" | while IFS= read -r d; do [[ -x $d/hc ]] || printf '%s:' "$d"; done)
iso() { perl -e 'my @t = gmtime(time - $ARGV[0]); printf "%04d-%02d-%02dT%02d:%02d:%02d.000Z", $t[5] + 1900, $t[4] + 1, @t[3, 2, 1, 0]' "$1"; }
# a transcript whose newest entry is so many seconds old, then an older snapshot and a line with no timestamp written now, as open sessions do
transcript() { printf '{"type":"user","timestamp":"%s"}\n{"type":"file-history-snapshot","snapshot":{"timestamp":"%s"}}\n{"type":"atis-latch"}\n' "$(iso "$2")" "$(iso 864000)" > "$P/$1.jsonl"; }
st() { CLAUDE_CODE_SESSION_ID=sess-viewer PATH=${2:-$L/bin:$PATH} req open | grep "^$1 " || true; }
mk() { echo "$2" | CLAUDE_CODE_SESSION_ID=$1 req new; }
b=$(mk sess-busy busy); i=$(mk sess-idle idle); g=$(mk sess-gone gone); e=$(mk sess-ended ended); r=$(mk sess-reused reused); d=$(mk sess-dead dead)
transcript sess-gone 259200; transcript sess-ended 7200; transcript sess-dead 600
set_seen() { perl -pi -e "s/^seen: .*/seen: $2/; s/^date: .*/date: ${3:-2020-01-01}/" "director/requests/open/$1.md"; }
set_seen "$r" 2020-01-01T00:00Z
st "$b" | grep -qE "other:sess-bus +live +\[pid $P1 " || fail "a busy session is not live, with its pid: $(st "$b")"
st "$i" | grep -qE 'idle 5h +\[t7 Copilot / 1\] idle$' || fail "an open, waiting session is not idle with the terminal its pid runs in: $(st "$i")"
st "$i" "$NOHC" | grep -qE "idle 5h +\[pid $P2 " || fail "with hc absent, an idle session does not show its pid: $(st "$i" "$NOHC")"
st "$g" | grep -qE 'gone 3d +gone$' || fail "a transcript rewritten now but silent 3 days is not gone: $(st "$g")"
st "$e" | grep -q 'ended 2h ' || fail "a session with no process, active 2 h ago, is not ended: $(st "$e")"
st "$d" | grep -q 'ended 10m ' || fail "a registry entry whose pid is not running counts as running: $(st "$d")"
st "$r" | grep -q 'gone ' || fail "a reused pid counts as the owner's process: $(st "$r")"
CLAUDE_CODE_SESSION_ID=sess-busy req open | grep "^$b " | grep -qE ' mine +live ' || fail "the owner's own request is not live"
x=$(echo "nobody's" | req new); st "$x" | grep -qE ' unowned +-  ' || fail "an unowned request has no - for its state: $(st "$x")"; req status "$x" dropped "t" > /dev/null
# the recorded terminal is shown, marked as past, once no process holds the session
w=$(echo "was" | HC_TERMINAL_ID=t9 PATH=$L/bin:$PATH CLAUDE_CODE_SESSION_ID=sess-gone req new); wf=director/requests/open/$w.md
has "$wf" 'terminal: t9'; grep -q '^where:' "$wf" && fail "a label was recorded for a terminal hc does not know"
st "$w" | grep -qE 'gone 3d +\[was t9\] was$' || fail "the recorded terminal is not the fallback: $(st "$w")"
# no transcript: the owner's last write (seen:) is the clock, and another session's write does not reset it
n=$(mk sess-nofile nofile); set_seen "$n" "$(iso 259200 | cut -c1-16)Z"
st "$n" | grep -q 'gone 3d ' || fail "no transcript, owner last wrote 3 days ago: not gone: $(st "$n")"
CLAUDE_CODE_SESSION_ID=sess-other req receipt "$n" https://example.com/x > /dev/null
st "$n" | grep -q 'gone 3d ' || fail "another session's write reset the owner's clock: $(st "$n")"
perl -ni -e 'print unless /^seen:/' "director/requests/open/$n.md"; st "$n" | grep -qE 'gone [0-9]+d ' || fail "no seen: line, an old date: not gone"
# without a readable registry, or one that doesn't list this session, the transcript decides alone
mv "$S" "$S.off"; transcript sess-fresh 60; f=$(mk sess-fresh fresh)
st "$e" | grep -q 'idle 2h ' || fail "with no registry, a session active 2 h ago is not idle: $(st "$e")"
st "$f" | grep -q ' live ' || fail "with no registry, a session active a minute ago is not live: $(st "$f")"
st "$g" | grep -q 'gone 3d ' || fail "with no registry, a silent session is not gone"
mkdir "$S"; echo 'not json' > "$S/1.json"; st "$e" | grep -q 'idle 2h ' || fail "an unreadable registry was trusted: $(st "$e")"
cp "$S.off/$P1.json" "$S/"; st "$e" | grep -q 'idle 2h ' || fail "a registry without this session was trusted: $(st "$e")"
rm -rf "${S:?}"; mv "$S.off" "$S"
# asks and lint surface orphaned requests; the band's columns stay as they were
req ask "$g" "pick a name" > /dev/null; req ask "$i" "merge it?" --yes-no > /dev/null
out=$(CLAUDE_CODE_SESSION_ID=sess-viewer PATH=$L/bin:$PATH req asks)
grep -qE "^$g	[0-9TZ:-]+	\[orphaned\] pick a name	open\$" <<< "$out" || fail "an orphaned request's ask is not marked: $out"
grep -qE "^$i	[0-9TZ:-]+	merge it\?	yes-no\$" <<< "$out" || fail "an idle request's ask changed: $out"
# --mine: the viewer's own requests and orphaned ones, not another live session's
m=$(echo "mine ask - [ ] x" | CLAUDE_CODE_SESSION_ID=sess-viewer req new)
CLAUDE_CODE_SESSION_ID=sess-viewer req ask "$m" "my question" > /dev/null
out=$(CLAUDE_CODE_SESSION_ID=sess-viewer PATH=$L/bin:$PATH req asks --mine)
grep -qE "^$m	[0-9TZ:-]+	my question	open\$" <<< "$out" || fail "--mine lost the session's own ask: $out"
grep -qE "^$g	[0-9TZ:-]+	\[orphaned\] pick a name	open\$" <<< "$out" || fail "--mine lost an orphaned ask: $out"
grep -q "^$i	" <<< "$out" && fail "--mine showed another live session's ask: $out"
CLAUDE_CODE_SESSION_ID= req asks --mine > /dev/null 2>&1 && fail "--mine without a session id was accepted"
req asks --bogus > /dev/null 2>&1 && fail "an unknown asks option was accepted"
CLAUDE_CODE_SESSION_ID=sess-viewer req status "$m" dropped "test" > /dev/null
out=$(CLAUDE_CODE_SESSION_ID=sess-viewer PATH=$L/bin:$PATH req lint) && fail "lint passed with an orphaned request"
grep -qF "$g is orphaned: its owner session sess-gon has been silent 3d and it has 1 open asks" <<< "$out" || fail "lint: $out"
grep -qE "($i|$e|$b) is orphaned" <<< "$out" && fail "lint called a request of a running or recently ended session orphaned: $out"
# adopt takes an orphaned request without --force and refuses an ended or idle one; two adopters at once: one wins
out=$(CLAUDE_CODE_SESSION_ID=sess-viewer req adopt "$g") || fail "adopt refused an orphaned request"
grep -q "orphaned: owner gone 3d" <<< "$out" || fail "adopt output: $out"
CLAUDE_CODE_SESSION_ID=sess-viewer req adopt "$e" 2>/dev/null && fail "adopt took an ended session's request without --force"
CLAUDE_CODE_SESSION_ID=sess-viewer req adopt "$i" 2>/dev/null && fail "adopt took an idle session's request without --force"
aps=(); for who in sess-a sess-b sess-c; do (CLAUDE_CODE_SESSION_ID=$who req adopt "$w" > "$L/adopt-$who" 2>&1 && echo 0 > "$L/rc-$who" || echo 1 > "$L/rc-$who") & aps+=("$!"); done; wait "${aps[@]}" || true
[[ $(cat "$L"/rc-sess-* | grep -c '^0$') == 1 ]] || fail "concurrent adopts of one orphan: $(cat "$L"/adopt-sess-*)"
# the owner's writes record its terminal and time; another session's write leaves them; outside Herdr the terminal is cleared
CLAUDE_CODE_SESSION_ID=sess-viewer HC_TERMINAL_ID=t7 PATH=$L/bin:$PATH req receipt "$g" https://example.com/y > /dev/null
has "director/requests/open/$g.md" 'terminal: t7'; has "director/requests/open/$g.md" 'where: Copilot / 1'; has "director/requests/open/$g.md" 'seen: '
CLAUDE_CODE_SESSION_ID=sess-other req receipt "$g" https://example.com/z > /dev/null; has "director/requests/open/$g.md" 'terminal: t7'
CLAUDE_CODE_SESSION_ID=sess-viewer req receipt "$g" https://example.com/w > /dev/null
grep -q '^terminal:\|^where:' "director/requests/open/$g.md" && fail "the owner's write outside Herdr kept the old terminal"
kill "$P1" "$P2" 2>/dev/null || true
for x in "$b" "$i" "$g" "$e" "$r" "$d" "$w" "$n" "$f"; do req status "$x" dropped --force "test" > /dev/null; done

# report-check stop hook
rc() { jq -n --arg m "$1" --arg c "$T" --argjson a "${2:-false}" '{last_assistant_message: $m, cwd: $c, stop_hook_active: $a}' | "$HERE/report-check"; }
mkdir -p director/reports; echo report > director/reports/R-0001-builder.md
[[ -z $(rc $'Done.\nFull report: director/reports/R-0001-builder.md') ]] || fail "report-check blocked a good reply"
rc 'Done, all good.' | grep -q '"block"' || fail "report-check let a reply without a report file through"
rc "$(printf 'line %s\n' $(seq 1 20); echo director/reports/R-0001-builder.md)" | grep -q 'is 21 lines' || fail "report-check let a long reply through"
# blank and whitespace-only lines don't count: 14 lines of text and a report path, spaced out, pass
[[ -z $(rc "$(printf 'line %s\n\n  \n' $(seq 1 14); echo director/reports/R-0001-builder.md)") ]] || fail "report-check counted blank lines"
mkdir -p dags; echo x > dags/a_dag.py
out=$(rc "$(printf 'line %s\n' $(seq 1 20); echo 'deleted dags/a_dag.py'; echo director/reports/R-0001-builder.md)")
grep -q 'in director/reports/R-0001-builder.md' <<< "$out" || fail "report-check named a source file as the report: $out"
rc "$(printf 'line %s\n' $(seq 1 20); echo 'deleted dags/a_dag.py')" | grep -q 'a_dag.py' && fail "report-check called a source file the report"
# report-check in a linked worktree: the report must be in the main checkout
git init -q wtmain && git -C wtmain -c user.name=t -c user.email=t@t commit -q --allow-empty -m i && git -C wtmain worktree add -q "$T/wtlinked" -b wt
WT=$(cd wtlinked && pwd -P); MAIN=$(cd wtmain && pwd -P)
mkdir -p wtlinked/director/reports; echo r > wtlinked/director/reports/X.md
wtrc() { jq -n --arg m "$1" --arg c "$WT" '{last_assistant_message: $m, cwd: $c}' | "$HERE/report-check"; }
out=$(wtrc 'Report: director/reports/X.md')
grep -q "$MAIN/director/reports/X.md" <<< "$out" || fail "report-check let a worktree-only report through: $out"
mkdir -p wtmain/director/reports; echo r > wtmain/director/reports/X.md
[[ -z $(wtrc 'Report: director/reports/X.md') ]] || fail "report-check blocked a report present in the main checkout"
[[ -z $(wtrc "Report: $MAIN/director/reports/X.md") ]] || fail "report-check blocked an absolute main-checkout path"
[[ -z $(rc 'Done, all good.' true) ]] || fail "report-check blocked twice in a row"
[[ -z $(echo '{}' | "$HERE/report-check") ]] || fail "report-check blocked on missing input"

# issue-check stop hook, with a fake gh on PATH
mkdir -p fakebin; cat > fakebin/gh <<'GH'
#!/usr/bin/env bash
[[ -n ${GH_FAIL:-} ]] && exit 1
[[ -n ${GH_SLEEP:-} ]] && sleep "$GH_SLEEP"
if [[ $2 == view ]]; then cat "$GH_ISSUE"; else echo "${GH_PRS:-[]}"; fi
GH
chmod +x fakebin/gh
ic() { jq -n --arg t "$1" '{agent_transcript_path: $t, stop_hook_active: ('"${2:-false}"')}' | PATH=$T/fakebin:$PATH "$HERE/issue-check"; }
brief() { jq -nc --arg c "$1" '{type: "user", message: {content: $c}}' > tr-$2.jsonl; echo '{"type":"assistant"}' >> tr-$2.jsonl; }
brief $'Fix it.\nIssue: acme/app#126  Job: build\nmore' b
brief $'Issue: acme/app#126  Job: plan' p
brief 'no issue line here' n
export GH_ISSUE=$T/issue.json
echo '{"state":"OPEN","assignees":[{"login":"x"}],"labels":[{"name":"ready-for-agent"}]}' > issue.json
ic tr-b.jsonl | grep -q 'acme/app#126' || fail "issue-check let an abandoned issue through"
[[ -z $(ic tr-p.jsonl) ]] || fail "issue-check blocked a plan job"
[[ -z $(ic tr-n.jsonl) ]] || fail "issue-check blocked a brief without an issue line"
[[ -z $(ic tr-b.jsonl true) ]] || fail "issue-check blocked twice in a row"
[[ -z $(GH_FAIL=1 ic tr-b.jsonl) ]] || fail "issue-check blocked on a gh failure"
[[ -z $(GH_PRS='[{"number":130,"body":"Closes #126."}]' ic tr-b.jsonl) ]] || fail "issue-check blocked an issue with an open PR"
ic tr-b.jsonl > /dev/null
GH_PRS='[{"number":131,"body":"see #1260 and acme/app#12 and 126 and #26"},{"number":132,"body":null}]' ic tr-b.jsonl | grep -q '"block"' || fail "issue-check took an unrelated PR for a link"
SECONDS=0; [[ -z $(GH_SLEEP=20 ISSUE_CHECK_TIMEOUT=1 ic tr-b.jsonl) ]] || fail "issue-check blocked on a hung gh"
[[ $SECONDS -lt 10 ]] || fail "issue-check did not time out a hung gh"
brief $'- **Issue: `acme/app#126`  Job: Build**' m
ic tr-m.jsonl | grep -q 'acme/app#126' || fail "issue-check missed a markdown-wrapped brief line"
echo '{"state":"OPEN","assignees":[],"labels":[{"name":"ready-for-agent"}]}' > issue.json
[[ -z $(ic tr-b.jsonl) ]] || fail "issue-check blocked an unassigned issue"
echo '{"state":"OPEN","assignees":[{"login":"x"}],"labels":[{"name":"needs-info"}]}' > issue.json
[[ -z $(ic tr-b.jsonl) ]] || fail "issue-check blocked a relabelled issue"
[[ -z $(echo '{}' | "$HERE/issue-check") ]] || fail "issue-check blocked on missing input"

# skill-check stop hook
sc() { jq -n --arg t "$1" '{agent_transcript_path: $t, stop_hook_active: ('"${2:-false}"')}' | "$HERE/skill-check" tdd code-review; }
skill() { jq -nc --arg s "$1" '{type: "assistant", message: {content: [{type: "tool_use", name: "Skill", input: {skill: $s}}]}}'; }
brief $'Issue: acme/app#126  Job: build' sb
sc tr-sb.jsonl | grep -q 'tdd, code-review' || fail "skill-check let a build job through with no skills"
skill mattpocock-skills:tdd >> tr-sb.jsonl
sc tr-sb.jsonl | grep -q 'not loaded yet: code-review\.' || fail "skill-check named a loaded skill as missing"
skill code-review >> tr-sb.jsonl
[[ -z $(sc tr-sb.jsonl) ]] || fail "skill-check blocked a build job that loaded its skills"
[[ -z $(sc tr-p.jsonl) ]] || fail "skill-check blocked a plan job"
[[ -z $(sc tr-n.jsonl) ]] || fail "skill-check blocked a brief without a Job line"
[[ -z $(sc tr-b.jsonl true) ]] || fail "skill-check blocked twice in a row"
cp tr-p.jsonl tr-pb.jsonl; jq -nc '{type: "user", message: {content: [{type: "text", text: "Your plan is approved.\nJob: **build**"}]}}' >> tr-pb.jsonl
sc tr-pb.jsonl | grep -q '"block"' || fail "skill-check missed a plan job resumed as a build"
skill tdd-extra >> tr-pb.jsonl; skill code-review >> tr-pb.jsonl
sc tr-pb.jsonl | grep -q 'not loaded yet: tdd\.' || fail "skill-check matched a skill by prefix"
[[ -z $(echo '{}' | "$HERE/skill-check" tdd) ]] || fail "skill-check blocked on missing input"

# director-audit on a synthetic transcript
cat > s.jsonl <<'EOF'
{"type":"user","cwd":"CWD","message":{"content":"hi"}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Agent","input":{"subagent_type":"general-purpose","name":"gdpr-card","description":"Create card"}}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Agent","input":{"subagent_type":"builder","name":"builder","description":"Build A"}}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"SendMessage","input":{"to":"builder","message":"next step"}}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Agent","input":{"subagent_type":"builder","name":"builder","description":"Build B"}}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Agent","input":{"subagent_type":"builder","description":"Build C"}}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Agent","input":{"subagent_type":"builder","name":"builder-nat-keepalive","description":"Build D"}}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Agent","input":{"subagent_type":"verifier","name":"verifier","description":"V1","prompt":"R-0001: check `deploy/prod/values.yaml` and `Emoji: 🔨`"}}]}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Agent","input":{"subagent_type":"verifier","name":"verifier-2","description":"V2","prompt":"R-0002: again `deploy/prod/values.yaml`, `Emoji: 🔨`, `only-once-here`"}}]}}
EOF
perl -pi -e "s#CWD#$T#" s.jsonl
a=$("$HERE/director-audit" s.jsonl)
grep -q 'name reused: builder (2 spawns)' <<< "$a" || fail "audit missed reuse: $a"
grep -q 'not a project role: general-purpose' <<< "$a" || fail "audit missed general-purpose: $a"
grep -q 'job-style name ×1: gdpr-card' <<< "$a" || fail "audit missed job name: $a"
grep -q "builder-nat-keepalive" <<< "$(grep job-style <<< "$a")" && fail "audit flagged a role-plus-topic name: $a"
grep -q 'unnamed: 1' <<< "$a" || fail "audit missed unnamed: $a"
grep -q 'follow-ups to existing workers: 1' <<< "$a" || fail "audit missed follow-ups: $a"
grep -q "repeated in briefs to verifier across requests (move to its role file): deploy/prod/values.yaml$" <<< "$a" || fail "audit missed repeated background: $a"

# req prune. Its HOME holds the profiles it reads; the suite itself is the running session that the registry names.
OLDHOME=$HOME; export HOME=$T/home; mkdir -p "$HOME"
proj=$CLAUDE_CONFIG_DIR/projects; reg=$CLAUDE_CONFIG_DIR/sessions; mkdir -p "$proj/home" "$proj/foreign" "$reg"; rm -f "${reg:?}"/*.json
g() { git -c user.email=t@t -c user.name=t "$@"; }
runs() { printf '{"sessionId":"%s","pid":%s,"status":"idle"}\n' "$1" $$ > "${2:-$reg}/$1.json"; }  # SID [REGISTRY]: a running session
runs suite
old() { local d; for d in "$@"; do find "$d" -exec touch -h -t 202601010000 {} +; done; }
P=$T/prune; git init -q --bare "$P/origin.git"; git init -q "$P/repo"; cd "$P/repo"
g commit -q --allow-empty -m base; git remote add origin "$P/origin.git"; git push -q "$P/origin.git" HEAD:main 2>/dev/null; git fetch -q origin
mkdir -p .claude/worktrees director/requests/open "$proj/home/sub-ended/subagents" "$proj/home/sub-live/subagents"; runs sub-live
for n in pushed dirty unpushed recent live nobody; do
  git worktree add -q -b "worktree-agent-$n" ".claude/worktrees/agent-$n" origin/main 2>/dev/null
  case $n in live) s=sub-live ;; nobody) continue ;; *) s=sub-ended ;; esac
  echo '{}' > "$proj/home/$s/subagents/agent-$n.jsonl"
done
echo x > .claude/worktrees/agent-dirty/f
(cd .claude/worktrees/agent-unpushed && g commit -q --allow-empty -m local)
for n in pushed dirty unpushed live nobody; do old ".claude/worktrees/agent-$n"; done
out=$(req prune)
[[ ! -d .claude/worktrees/agent-pushed ]] || fail "prune kept a clean pushed worktree: $out"
git show-ref -q refs/heads/worktree-agent-pushed && fail "prune left the branch of a removed worktree"
for n in dirty unpushed recent live nobody; do [[ -d .claude/worktrees/agent-$n ]] || fail "prune removed $n: $out"; done
grep -q 'agent-live: its session is open' <<< "$out" || fail "an open session's agent worktree not named: $out"
grep -q 'pruned 1 worktrees and 0 scratch entries, kept 4; 1 more worktrees in these repos are not tied' <<< "$out" || fail "prune summary: $out"

# squash-merged worktrees in other repos, under the scratchpad a worker's transcript records
cd "$T"; N=$(mktemp -d); trap 'rm -rf "${T:?}" "${N:?}"' EXIT; mkdir -p "$N/director/requests/open" "$N/director/requests/closed" "$N/director/reports"; touch "$N/DIRECTOR.md"
snap() { printf '{"type":"attachment","timestamp":"2026-01-01T00:00:00Z","attachment":{"snapshot":{"scratchpadDirectory":"%s"}}}\n' "$2" >> "$proj/${3:-home}/$1.jsonl"; }  # SID DIR [PROJECT]
row() { printf '2026-01-01T00:00:00Z\t%s\tbuilder\t/x\t%s\tp1\tdir-1\n' "$1" "$1" >> "$N/director/workers.tsv"; }
big() { dd if=/dev/zero of="$1" bs=1048576 count=2 2>/dev/null; }
pad() { local d=$T/claude-1/s/$1/scratchpad; mkdir -p "$d"; row "w-$1"; snap "w-$1" "$d"; echo "$d"; }  # NUMBER: the scratchpad of an ended worker w-NUMBER
R=$T/other; git init -q --bare "$R-origin.git"; git init -q "$R"; git -C "$R" symbolic-ref HEAD refs/heads/main; cd "$R"
echo a > a; echo b > b; g add a b; g commit -q -m base; git remote add origin "$R-origin.git"; git push -q "$R-origin.git" HEAD:main 2>/dev/null; git fetch -q origin
git remote set-head origin main >/dev/null
mine=$(pad 111); other=$T/claude-1/s/222/scratchpad; mkdir -p "$other"; snap w-foreign "$other" foreign
# reading another session's scratchpad path does not make it this home's
printf '{"type":"user","timestamp":"2026-01-01T00:00:00Z","message":{"content":"see %s/foreign"}}\n' "$other" >> "$proj/home/w-111.jsonl"
for n in squash stale dirty; do git worktree add -q -b "t-$n" "$mine/$n" origin/main 2>/dev/null; done
git worktree add -q -b t-foreign "$other/foreign" origin/main 2>/dev/null
for n in squash stale dirty; do (cd "$mine/$n" && echo "$n" > "f-$n" && g add . && g commit -q -m "$n"); done
# main squash-merges both, then changes the file of "stale" again
echo squash > f-squash; echo stale > f-stale; g add f-squash f-stale; g commit -q -m "squash merge"
echo later > f-stale; g commit -qam "later change"; git push -q "$R-origin.git" HEAD:main; git fetch -q origin
echo dirt > "$mine/dirty/zzz"; old "$mine" "$other"
cd "$N"; out=$(req prune)
[[ ! -d $mine/squash ]] || fail "squash-merged worktree kept: $out"
for d in "$mine/stale" "$mine/dirty" "$other/foreign"; do [[ -d $d ]] || fail "prune removed $d: $out"; done
grep -q "pruned 1 worktrees and 0 scratch entries, kept 2; 1 more worktrees in these repos are not tied" <<< "$out" || fail "other-repo prune summary: $out"
git -C "$R" show-ref -q refs/heads/t-squash || fail "prune deleted a branch in another repo"
has director/prune.log "/squash"

# non-ASCII and renamed files, apostrophe repo path, patch-id landing
cd "$R"
echo m > mm; g add mm; g commit -q -m m2; git push -q "$R-origin.git" HEAD:main; git fetch -q origin
for n in uni ren pid pidx; do git worktree add -q -b "t-$n" "$mine/$n" origin/main 2>/dev/null; done
(cd "$mine/uni" && echo u > "Málaga.txt" && g add . && g commit -q -m uni)
(cd "$mine/ren" && git mv b b2 && g commit -qm ren)
for n in pid pidx; do (cd "$mine/$n" && echo p > "p-$n" && g add . && g commit -q -m "$n"); done
echo b > b2; g add b2; g commit -q -m "b2 only"
echo p > p-pid; g add p-pid; g commit -q -m "squash pid"; echo later > p-pid; g commit -qam "later pid"
echo different > p-pidx; g add p-pidx; g commit -q -m "other pidx"; echo later > p-pidx; g commit -qam "later pidx"
git push -q "$R-origin.git" HEAD:main; git fetch -q origin
RA="$T/it's #1 repo"; git clone -q "$R" "$RA"; git -C "$RA" worktree add -q -b t-apos "$mine/apos" origin/main; old "$mine"
cd "$N"; out=$(req prune)
for n in uni ren pidx; do [[ -d $mine/$n ]] || fail "prune removed $n: $out"; done
[[ ! -d $mine/pid ]] || fail "patch-id landed worktree kept: $out"
[[ ! -d $mine/apos ]] || fail "apostrophe repo not pruned: $out"

# patch-id must not ignore whitespace: same line at another indent is not the same change
cd "$R"; printf 'p:\n  a: 1\n' > y.yaml; g add y.yaml; g commit -q -m y; git push -q "$R-origin.git" HEAD:main; git fetch -q origin
git worktree add -q -b t-ws "$mine/ws" origin/main; (cd "$mine/ws" && printf 'p:\n  a: 1\nb: 2\n' > y.yaml && g commit -qam ws)
printf 'p:\n  a: 1\n  b: 2\n' > y.yaml; g commit -qam nested; echo z > z; g add z; g commit -q -m z; echo zz > z; g commit -qam zz; git push -q "$R-origin.git" HEAD:main; git fetch -q origin
old "$mine"; cd "$N"; out=$(req prune); [[ -d $mine/ws ]] || fail "whitespace-only patch-id match removed: $out"

# worktrees outside a scratchpad are this home's when a session's command made that exact path in that repo, as git made it
W=$T/spots; mkdir -p "$W"
call() { # SID PROJECT COMMAND: a Bash call in $R from 10:00:00 to 10:00:05 UTC on 2026-01-02
  jq -nc --arg c "$3" --arg d "$R" '{type:"assistant",timestamp:"2026-01-02T10:00:00.100Z",cwd:$d,message:{content:[{type:"tool_use",id:"t1",name:"Bash",input:{command:$c}}]}}' >> "$proj/$2/$1.jsonl"
  jq -nc '{type:"user",timestamp:"2026-01-02T10:00:05.100Z",message:{content:[{type:"tool_result",tool_use_id:"t1",content:""}]}}' >> "$proj/$2/$1.jsonl"
}
spot() { # DIR HH:MM:SS [REPO] (UTC, 2026-01-02): a pushed, idle worktree that git made then
  git -C "${3:-$R}" worktree add -q --detach "$1" origin/main; old "$1"
  TZ=UTC touch -t "20260102${2:0:2}${2:3:2}.${2:6:2}" "$(git -C "$1" rev-parse --absolute-git-dir)/commondir"
}
for n in "$T/other-topic" "$R/.claude/worktrees/topic" "$W/sub" "$W/var" "$W/theirs/topic" "$W/loop" "$W/told" "$W/subst"; do spot "$n" 10:00:03; done
row w-sib; call w-sib home 'git worktree add -q ../other-topic origin/main 2>&1 | tail -1; D=.claude/worktrees; git worktree add --detach "$D/topic"'
mkdir -p "$proj/home/w-sib/subagents"; call w-sib/subagents/agent-a1 home "cd $W && git -C $R worktree add -b x $W/sub"
row w-var; call w-var home "W=$W"$'\n'"git worktree add \"\${W}/var\" origin/main"
# kept: another home made the same name elsewhere at the same moment, and that home's session is open
call w-foreign foreign "git worktree add $W/theirs/topic"; runs w-foreign
# kept: named but made at another time; the same path but another repo; a loop's path; a command that is only text; one
# whose path a substitution gives
spot "$W/late" 11:00:00; row w-late; call w-late home "git worktree add $W/late"
spot "$W/repo2" 10:00:03 "$RA"; spot "$W/ra" 10:00:03 "$RA"; row w-repo2; call w-repo2 home "git worktree add $W/repo2; cd \"$RA\"; git worktree add $W/ra"
row w-loop; call w-loop home "for n in loop; do git worktree add $W/\$n; done"
row w-told; call w-told home "cat > brief <<'EOF'"$'\n'"git worktree add $W/told"$'\nEOF\n'"echo 'git worktree add $W/told'"
row w-subst; call w-subst home "D=$W/subst; D=\$(pick); git worktree add \$D"
out=$(req prune)
for d in "$T/other-topic" "$R/.claude/worktrees/topic" "$W/sub" "$W/var" "$W/ra"; do [[ ! -d $d ]] || fail "worktree $d not tied to its session: $out"; done
for d in theirs/topic late repo2 loop told subst; do [[ -d $W/$d ]] || fail "removed $d, which nothing proves is this home's: $out"; done
rm -f "${reg:?}/w-foreign.json"

# a running process, and ignored files that may be work, keep a worktree: also inside folders a build writes
spots=(busy-é locked env notes benv bdata bnote modenv built same)
printf '%s\n' '.env*' notes/ node_modules/ build/ > "$R/.git/info/exclude"; row w-ign; echo K=2 > "$R/.env"
for n in "${spots[@]}"; do git -C "$R" worktree add -q --detach "$W/$n" origin/main; mkdir -p "$W/$n"/{build,node_modules/dep}; done
echo K=1 > "$W/env/.env.local"; mkdir "$W/notes/notes"; echo n > "$W/notes/notes/a"; echo K=2 > "$W/same/.env"
echo K=1 > "$W/benv/build/.env"; echo 1,2 > "$W/bdata/build/unique.csv"; echo n > "$W/bnote/build/findings.md"; echo K=1 > "$W/modenv/node_modules/.env"
echo j > "$W/built/build/x.js"; echo j > "$W/built/node_modules/dep/README.md"
c=""; for n in "${spots[@]}"; do c+="git worktree add $W/$n; "; TZ=UTC touch -t 202601021000.03 "$(git -C "$W/$n" rev-parse --absolute-git-dir)/commondir"; old "$W/$n"; done; call w-ign home "$c"
git -C "$R" worktree lock "$W/locked"
(cd "$W/busy-é" && exec sleep 120) & busy=$!
until [[ $(req prune --dry-run) == *": a running process uses it"* ]]; do kill -0 $busy || fail "never saw the running process"; done
out=$(req prune --dry-run); [[ -d $W/built && $out == *"would remove "*"/built"* && $out == *"dry run: pruned 2 "* ]] || fail "dry run: $out"
# an lsof that fails, or warns, after printing part of the list prunes nothing
mkdir -p "$T/lsofbin"
for how in 'exit 1' 'echo "lsof: WARNING" >&2'; do
  printf '#!/bin/sh\necho n/irrelevant\n%s\n' "$how" > "$T/lsofbin/lsof"; chmod +x "$T/lsofbin/lsof"
  out=$(PATH=$T/lsofbin:$PATH req prune 2>&1) && fail "pruned with a partial process list ($how): $out"
  [[ $out == *"nothing pruned"* && -d $W/built ]] || fail "partial process list ($how): $out"
done
out=$(req prune); kill $busy; wait $busy 2>/dev/null || true
for n in busy-é locked env notes benv bdata bnote modenv; do [[ -d $W/$n ]] || fail "prune removed $n: $out"; done
for n in built same; do [[ ! -d $W/$n ]] || fail "prune kept $n: $out"; done
grep -q "/benv: ignored file build/.env may be someone's work" <<< "$out" || fail "ignored file not named: $out"

# a scratchpad is judged whole: seven quiet days, and nobody using it
days() { perl -e 'my $t = time - shift() * 86400; utime $t, $t, @ARGV or die' "$@"; }
data=$(pad 301); mkdir "$data/deep"; for n in measurements.csv shot.png deep/new; do big "$data/$n"; done; echo q > "$data/query.sql"
old "$data"; days 6 "$data/deep/new"
out=$(req prune); [[ -f $data/measurements.csv ]] || fail "cleared a scratchpad with a file from 6 days ago: $out"
grep -q '^kept s/301/scratchpad: changed in the last 7 days$' <<< "$out" || fail "recent scratchpad not named, or named by a path that would keep it: $out"
days 8 "$data/deep/new"
kept() { [[ -f $data/measurements.csv ]] || fail "cleared a scratchpad although $1: $2"; grep -q "^kept s/301/scratchpad: $3" <<< "$2" || fail "reason for $1: $2"; }
# an open request that used it: through its worker, its owner, its own text, or a report of it
req_file() { printf -- '---\nid: R-0001\nowner: %s\nworkers: [%s]\n---\n%s\n' "$1" "$2" "$3" > director/requests/open/R-0001.md; }
req_file someone 'x, w-301, y' ''; kept "its worker's request is open" "$(req prune)" 'R-0001 is open'
req_file w-301 '' ''; kept "its owner's request is open" "$(req prune)" 'R-0001 is open'
req_file someone '' "data in $data/shot.png"; kept "an open request names it" "$(req prune)" 'an open request names it'
req_file someone '' ''; echo "See \`$data/shot.png\`" > director/reports/R-0001-analyst.md; kept "a report of an open request names it" "$(req prune)" 'an open request names it'
rm director/requests/open/R-0001.md
# a running session of another home and another profile that names it; its registry file may be half-written
mkdir -p "$HOME/.claude-two/sessions" "$HOME/.claude-two/projects/p"; runs far "$HOME/.claude-two/sessions"; echo '}}' >> "$HOME/.claude-two/sessions/far.json"
printf '{"type":"user","message":{"content":"look in (%s)"}}\n' "$(dirname "$data")" > "$HOME/.claude-two/projects/p/far.jsonl"
kept "another home's running session names it" "$(req prune)" 'a running session uses it'
rm -f "${HOME:?}/.claude-two/sessions/far.json"; runs w-301; kept "its session is running" "$(req prune)" 'a running session uses it'; rm -f "${reg:?}/w-301.json"
sleep 120 < "$data/shot.png" & busy=$!; kept "a process has a file open" "$(req prune)" 'a running process uses it'; kill $busy; wait $busy 2>/dev/null || true
chmod 000 "$data/deep"; kept "part of it can't be read" "$(req prune)" "part of it can't be read"; chmod 755 "$data/deep"
# when the running sessions can't all be told, nothing goes
printf '{"pid":%s}\n' $$ > "$reg/odd.json"; out=$(req prune 2>&1) && fail "pruned with an unnamed running session: $out"; rm -f "${reg:?}/odd.json"
out=$(CLAUDE_CODE_SESSION_ID=not-listed req prune 2>&1) && fail "pruned though the registry lacks this session: $out"
out=$(req scratch); [[ -z $out ]] || fail "listed a small scratchpad: $out"
[[ -f $data/measurements.csv ]] || fail "a refused prune cleared data"
out=$(req prune)
for n in measurements.csv shot.png deep; do [[ ! -e $data/$n ]] || fail "quiet scratchpad: $n not cleared: $out"; done
[[ -f $data/query.sql ]] || fail "cleared a small file: $out"

# what stays in a quiet scratchpad (here the older form, whose path names home and session): unsaved git work under any
# ref, notes, .env files, also in a build folder
quiet=$T/claude-1/$(pwd -P | sed 's/[^A-Za-z0-9-]/-/g')/w-old/scratchpad; mkdir -p "$quiet"/{out,build,noted,envd,readme}; row w-old
for n in out/x build/x noted/x envd/x readme/x download.zip; do big "$quiet/$n"; done
echo n > "$quiet/noted/findings.md"; echo K=1 > "$quiet/envd/.env"; echo K=1 > "$quiet/build/.env"; echo r > "$quiet/readme/readme.md"
for n in pushed commit branch stash dirty tag note tagobj ignored; do git clone -q "$R-origin.git" "$quiet/c-$n" -b main; big "$quiet/c-$n/.git/pad"; done
(cd "$quiet/c-commit" && g commit -q --allow-empty -m local); (cd "$quiet/c-branch" && git checkout -q -b b && g commit -q --allow-empty -m local && git checkout -q main)
(cd "$quiet/c-stash" && echo s > a && g stash -q); echo d > "$quiet/c-dirty/new"
(cd "$quiet/c-tag" && git checkout -q --detach && echo u > unique && g add unique && g commit -qm u && git tag only-backup && git checkout -q main)
(cd "$quiet/c-note" && g notes add -m n); (cd "$quiet/c-tagobj" && g tag -a v1 -m 'words only here')
printf 'build/\n' > "$quiet/c-ignored/.git/info/exclude"; mkdir "$quiet/c-ignored/build"; echo K=1 > "$quiet/c-ignored/build/.env"
git init -q --bare "$quiet/bare.git"; big "$quiet/bare.git/pad"
git init -q "$quiet/norem"; (cd "$quiet/norem" && g commit -q --allow-empty -m x); big "$quiet/norem/.git/pad"
git clone -q "$quiet/norem" "$quiet/inner"; big "$quiet/inner/.git/pad"
git clone -q "$R" "$quiet/holds"; big "$quiet/holds/.git/pad"; git -C "$quiet/holds" worktree add -q --detach "$W/of-holds"
old "$quiet"; out=$(req prune)
for n in out download.zip c-pushed; do [[ ! -e $quiet/$n ]] || fail "scratch $n not cleared: $out"; done
for n in noted/findings.md envd/.env build/.env readme/readme.md c-commit c-branch c-stash c-dirty c-tag c-note c-tagobj c-ignored/build/.env bare.git norem inner holds; do [[ -e $quiet/$n ]] || fail "scratch $n lost: $out"; done
# another home's scratchpad stays, however old
big "$other/z"; old "$other"; out=$(req prune); [[ -f $other/z ]] || fail "cleared another home's scratchpad: $out"

# req scratch: the largest three from the last prune's measurements, in one line, without their full path
now=$(date +%s); mkdir -p "$T/claude-1/s"/{401,402,403,404}/scratchpad
for r in "401 22020096 7200 R-0188 is open" "402 1048576 864000 " "403 524288 864000 " "404 209715 864000 " "gone 99999999 1 "; do read -r n kb age why <<< "$r"
  printf '%s\t%s\t%s\t%s\t%s\n' $((now - 3600)) "$kb" $((now - age)) "$T/claude-1/s/$n/scratchpad" "$why"; done | sort -t$'\t' -k2,2nr > director/scratch-sizes.tsv
[[ $(req scratch) == "largest scratchpads, measured 1h ago: s/401/scratchpad 21.0 GB, last changed 2h ago (R-0188 is open); s/402/scratchpad 1.0 GB, last changed 10d ago; s/403/scratchpad 0.5 GB, last changed 10d ago" ]] || fail "req scratch: $(req scratch)"
export HOME=$OLDHOME

# link: the fixed path points at these scripts, and a real folder there is left alone
B=$T/share/bin
DIRECTOR_BIN=$B "$HERE/link" > /dev/null || fail "link failed"
[[ $(readlink "$B") == "$HERE" ]] || fail "link points at $(readlink "$B")"
DIRECTOR_BIN=$B "$HERE/link" > /dev/null || fail "link not idempotent"
mkplug() { mkdir -p "$T/v/$1/.claude-plugin" "$T/v/$1/skills/director" && cp -R "$HERE" "$T/v/$1/skills/director/" && printf '{\n  "version": "%s"\n}\n' "$1" > "$T/v/$1/.claude-plugin/plugin.json"; }
mkplug 99.9.10; mkplug 99.9.2; NEW=$T/v/99.9.10/skills/director/scripts OLD=$T/v/99.9.2/skills/director/scripts
DIRECTOR_BIN=$B "$NEW/link" > /dev/null; out=$(DIRECTOR_BIN=$B "$OLD/link"); [[ $out == *"left as is"* ]] || fail "link did not keep the newer copy"
[[ $(readlink "$B") == "$NEW" ]] || fail "link went back to an older copy: $(readlink "$B")"
mv "$T/v/99.9.10" "$T/v/gone"; DIRECTOR_BIN=$B "$OLD/link" > /dev/null; [[ $(readlink "$B") == "$OLD" ]] || fail "link kept a removed copy"
rm "$B" && mkdir -p "$B"
DIRECTOR_BIN=$B "$HERE/link" > /dev/null 2>&1 && fail "link replaced a real folder"
rm -rf "${B:?}"
unset HERDR_ENV HERDR_PANE_ID HERDR_WORKSPACE_ID  # the suite may itself run in a herdr pane
DIRECTOR_BIN=$B HC_TERMINAL_ID= "$HERE/link" | grep -q Herdr && fail "link announced Herdr outside it"
mkdir -p "$T/fakehc"; printf "#!/bin/sh\n" > "$T/fakehc/hc"; chmod +x "$T/fakehc/hc"
DIRECTOR_BIN=$B HC_TERMINAL_ID=t9 PATH=$T/fakehc:$PATH "$HERE/link" | grep -q "Herdr terminal t9: read hc.md" || fail "link did not announce Herdr"
printf '#!/bin/sh\n' > "$T/fakehc/herdr"; chmod +x "$T/fakehc/herdr"
DIRECTOR_BIN=$B HC_TERMINAL_ID= HERDR_ENV=1 HERDR_PANE_ID=w1:p2 PATH=$T/fakehc:$PATH "$HERE/link" | grep -q "Herdr pane w1:p2: read hc.md" || fail "link did not announce the herdr server"
DIRECTOR_BIN=$B HERDR_ENV=1 PATH=$T/fakehc:$PATH "$HERE/link" | grep -q Herdr && fail "link announced herdr without a pane"

# hc-worker: refuses outside Herdr, without a role file, or in an untrusted folder; else runs hc
H=$T/hc; mkdir -p "$H/bin" "$H/cfg" "$H/proj/sub/.claude/agents" "$H/other/.claude/agents"
printf '#!/bin/sh\nprintf "%%s\\n" "$@" > "%s/args"; pwd -P > "%s/cwd"; [ -n "$FAKE_ADDR" ] && printf "{\\"address\\":\\"%%s\\"}\\n" "$FAKE_ADDR"; exit 0\n' "$H" "$H" > "$H/bin/hc"; chmod +x "$H/bin/hc"
touch "$H/proj/sub/.claude/agents/builder.md" "$H/other/.claude/agents/builder.md"
jq -n --arg p "$H/proj" '{projects: {($p): {hasTrustDialogAccepted: true}}}' > "$H/cfg/.claude.json"
hcw() { local d=$1; shift; (cd "$d" && PATH=$H/bin:$PATH CLAUDE_CONFIG_DIR=$H/cfg "$HERE/hc-worker" "$@"); }
echo brief | HC_TERMINAL_ID= hcw "$H/proj/sub" b builder sonnet medium 2>/dev/null && fail "hc-worker ran outside Herdr"
export HC_TERMINAL_ID=t1
echo brief | hcw "$H/proj/sub" b verifier sonnet medium 2>/dev/null && fail "hc-worker ran without a role file"
echo brief | hcw "$H/other" b builder sonnet medium 2>/dev/null && fail "hc-worker ran in an untrusted folder"
printf 'the brief\nline 2' | hcw "$H/proj/sub" builder-x builder sonnet high -- --permission-mode auto || fail "hc-worker refused a trusted subfolder"
has "$H/args" 'builder-x'; has "$H/args" 'director.role=builder'; has "$H/args" '--permission-mode'
has "$H/args" "CLAUDE_CONFIG_DIR=$H/cfg"
[[ $(tail -2 "$H/args") == $'the brief\nline 2' ]] || fail "brief not passed last: $(cat "$H/args")"
ca() { sed -n '/^--agent$/,$p' "$H/args"; }  # claude's own arguments; hc run has a --name of its own
[[ $(ca | grep -A1 -x -- '--name' | tail -1) == builder-x ]] || fail "hc-worker did not pass --name: $(cat "$H/args")"
echo brief | hcw "$H/proj/sub" builder-y builder sonnet high -- --name custom || fail "hc-worker refused an explicit --name"
[[ $(ca | grep -c -x -- '--name') == 1 && $(ca | grep -A1 -x -- '--name' | tail -1) == custom ]] || fail "explicit --name did not win: $(cat "$H/args")"
# --repo: the worker starts in the other repo with its role; the report path must point home
mkdir -p "$H/proj/home" "$H/proj/nerea/.claude/agents"; touch "$H/proj/nerea/.claude/agents/infra-builder.md"
HOMEP=$(cd "$H/proj/home" && pwd -P)
echo "Report: director/reports/R-0001-x.md" | hcw "$H/proj/home" --repo ../nerea ib infra-builder sonnet medium 2>/dev/null && fail "hc-worker --repo took a relative report path"
echo "Report: $HOMEP/director/reports/R-0001-x.md" | hcw "$H/proj/home" --repo ../nerea infra-builder-x infra-builder sonnet medium || fail "hc-worker --repo refused a good brief"
[[ $(cat "$H/cwd") == "$(cd "$H/proj/nerea" && pwd -P)" ]] || fail "hc-worker --repo ran in $(cat "$H/cwd")"
has "$H/args" 'infra-builder-x'
# workers.tsv: one line per worker in the home project, with the session id the worker was started with
[[ ! -e $H/proj/home/director/workers.tsv ]] || rm "$H/proj/home/director/workers.tsv"
echo "Report: $HOMEP/director/reports/R-0001-x.md" | FAKE_ADDR=t9 CLAUDE_CODE_SESSION_ID=dir-sess-1 hcw "$H/proj/home" --repo ../nerea infra-builder-y infra-builder sonnet medium > "$H/stdout" || fail "hc-worker failed"
grep -q '"address":"t9"' "$H/stdout" || fail "hc-worker hid hc's output: $(cat "$H/stdout")"
wsid=$(grep -A1 -x -- '--session-id' "$H/args" | tail -1)
[[ $wsid =~ ^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]] || fail "hc-worker passed no session id to claude: $(cat "$H/args")"
[[ $(wc -l < "$H/proj/home/director/workers.tsv" | tr -d " ") == 1 ]] || fail "workers.tsv: $(cat "$H/proj/home/director/workers.tsv")"
[[ ! -e $H/proj/nerea/director/workers.tsv ]] || fail "workers.tsv written in the other repo"
IFS=$'\t' read -r w_t w_name w_role w_cwd w_sid w_term w_dir < "$H/proj/home/director/workers.tsv"
[[ $w_t =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$ && $w_name == infra-builder-y && $w_role == infra-builder && $w_cwd == "$(cd "$H/proj/nerea" && pwd -P)" && $w_sid == "$wsid" && $w_term == t9 && $w_dir == dir-sess-1 ]] || fail "workers.tsv fields: $(cat "$H/proj/home/director/workers.tsv")"
echo "Report: $HOMEP/director/reports/R-0001-x.md" | hcw "$H/proj/home" --repo ../nerea infra-builder-z infra-builder sonnet medium || fail "hc-worker failed with no terminal address"
[[ $(wc -l < "$H/proj/home/director/workers.tsv" | tr -d " ") == 2 ]] || fail "workers.tsv did not grow"
[[ $(tail -1 "$H/proj/home/director/workers.tsv" | awk -F'\t' '{print NF ":" $6 ":" $7}') == "7::" ]] || fail "workers.tsv line without terminal or director session: $(tail -1 "$H/proj/home/director/workers.tsv")"
echo brief | hcw "$H/proj/home" b norole sonnet medium 2>/dev/null || true; [[ $(wc -l < "$H/proj/home/director/workers.tsv" | tr -d " ") == 2 ]] || fail "a refused worker was recorded"
echo "Report: $HOMEP/director/reports/R-0001-x.md" | hcw "$H/proj/home" --repo ../missing ib infra-builder sonnet medium 2>/dev/null && fail "hc-worker --repo ran in a missing folder"
echo "Report: $HOMEP/director/reports/R-0001-x.md" | hcw "$H/proj/home" --repo "$H/other" ib builder sonnet medium 2>/dev/null && fail "hc-worker --repo ran in an untrusted folder"
# Worker mode from DIRECTOR.md: applied unless the director passes a mode; bypassPermissions is refused
mkdir -p "$H/proj/home/.claude/agents"; touch "$H/proj/home/.claude/agents/builder.md"
echo brief | hcw "$H/proj/home" wm1 builder sonnet medium || fail "hc-worker failed with no Worker mode line"
grep -q -- '--permission-mode' "$H/args" && fail "hc-worker passed a mode with no Worker mode line"
printf '## Standing approvals\n- Worker mode: auto (2026-12-01)\n' > "$H/proj/home/DIRECTOR.md"
echo brief | hcw "$H/proj/home" wm2 builder sonnet medium || fail "hc-worker failed with Worker mode: auto"
[[ $(grep -A1 -x -- '--permission-mode' "$H/args" | tail -1) == auto ]] || fail "Worker mode: auto not passed: $(cat "$H/args")"
echo brief | hcw "$H/proj/home" wm3 builder sonnet medium -- --permission-mode acceptEdits || fail "hc-worker failed with an explicit mode"
[[ $(grep -c -x -- '--permission-mode' "$H/args") == 1 && $(grep -A1 -x -- '--permission-mode' "$H/args" | tail -1) == acceptEdits ]] || fail "explicit mode did not win: $(cat "$H/args")"
printf -- '- Worker mode: bypassPermissions\n' > "$H/proj/home/DIRECTOR.md"; rm -f "$H/args"
echo brief | hcw "$H/proj/home" wm4 builder sonnet medium 2>/dev/null && fail "hc-worker took Worker mode: bypassPermissions from the file"
[[ ! -e $H/args ]] || fail "hc ran for a refused bypassPermissions mode"
echo brief | hcw "$H/proj/home" wm5 builder sonnet medium -- --permission-mode acceptEdits || fail "an explicit mode did not override a bypassPermissions line"
[[ $(grep -A1 -x -- '--permission-mode' "$H/args" | tail -1) == acceptEdits ]] || fail "explicit mode lost: $(cat "$H/args")"
echo brief | hcw "$H/proj/home" wm6 builder sonnet medium -- --permission-mode=plan || fail "hc-worker refused --permission-mode=plan"
[[ $(grep -c -- 'permission-mode' "$H/args") == 1 ]] || fail "--permission-mode=plan was doubled: $(cat "$H/args")"
for v in '* Worker mode: acceptEdits' '1. worker mode: acceptEdits' '- **Worker mode:** acceptEdits' '- Worker mode: `acceptEdits`'; do
  printf '%s\n' "$v" > "$H/proj/home/DIRECTOR.md"
  echo brief | hcw "$H/proj/home" wm7 builder sonnet medium || fail "hc-worker failed on: $v"
  [[ $(grep -A1 -x -- '--permission-mode' "$H/args" | tail -1) == acceptEdits ]] || fail "mode not read from: $v"
done
for v in '- Worker mode: yolo' '- Worker mode: Auto' '- Worker mode: <auto, acceptEdits or default> (<date given>)'; do
  printf '%s\n' "$v" > "$H/proj/home/DIRECTOR.md"; rm -f "$H/args"
  echo brief | hcw "$H/proj/home" wm8 builder sonnet medium 2>/dev/null && fail "hc-worker took: $v"
  [[ ! -e $H/args ]] || fail "hc ran for: $v"
done
# prose is not a setting: no colon after "worker mode", or the key in mid-line, passes no mode and is not refused
for v in 'Worker modes are discussed in bootstrap.md' '- Worker mode changes need the user: never bypassPermissions' 'Worker mode is auto' '- Worker mode - auto' \
         '- Approved: Worker mode: auto' '> Worker mode: auto' '- The worker mode is auto' '- Workers in worker mode auto'; do
  printf '%s\n' "$v" > "$H/proj/home/DIRECTOR.md"; rm -f "$H/args"
  echo brief | hcw "$H/proj/home" wm11 builder sonnet medium || fail "hc-worker refused prose: $v"
  grep -q -- '--permission-mode' "$H/args" && fail "hc-worker took a mode from prose: $v"
done
# --repo reads the home project's DIRECTOR.md, not the other repo's
printf -- '- Worker mode: plan\n' > "$H/proj/home/DIRECTOR.md"; printf -- '- Worker mode: auto\n' > "$H/proj/nerea/DIRECTOR.md"
echo "Report: $HOMEP/director/reports/R-0001-x.md" | hcw "$H/proj/home" --repo ../nerea wm9 infra-builder sonnet medium || fail "hc-worker --repo with a Worker mode failed"
[[ $(grep -A1 -x -- '--permission-mode' "$H/args" | tail -1) == plan ]] || fail "--repo did not use the home DIRECTOR.md: $(cat "$H/args")"
rm "$H/proj/nerea/DIRECTOR.md"
# bash 3.2 (macOS /bin/bash) treats an empty array as unset under set -u
if [[ -x /bin/bash && $BASH != /bin/bash ]]; then
  rm "$H/proj/home/DIRECTOR.md"
  (cd "$H/proj/home" && echo brief | PATH=$H/bin:$PATH CLAUDE_CONFIG_DIR=$H/cfg /bin/bash "$HERE/hc-worker" wm10 builder sonnet medium) || fail "hc-worker fails under /bin/bash with no mode"
fi
rm -f "$H/proj/home/DIRECTOR.md"
# Worker env: a DIRECTOR.md line names a command that sets and unsets the worker's environment per role, or refuses it
WE=$H/proj/home/tools/wenv; mkdir -p "${WE%/*}"
for r in analyst auditor verifier tracker; do touch "$H/proj/home/.claude/agents/$r.md"; done
cat > "$WE" <<EOF
#!/bin/sh
pwd -P > "$H/we-cwd"; echo "\$1" > "$H/we-role"
case "\$1" in
  analyst) printf 'FOO=bar baz\n-SECRET_X\n\nPIN=1\n' ;;
  auditor) echo "no login: ask the user" >&2; exit 2 ;;
  verifier) exit 3 ;;
  tracker) echo 'not a pair' ;;
esac
EOF
chmod +x "$WE"; rm -f "$H/we-role"
echo brief | hcw "$H/proj/home" we0 analyst sonnet medium || fail "hc-worker failed with no Worker env line"
[[ ! -e $H/we-role ]] || fail "hc-worker ran a Worker env command with no line"
grep -qx -- '-u' "$H/args" && fail "hc-worker unset a variable with no Worker env line: $(cat "$H/args")"
for v in '- Worker env: tools/missing' '- Worker env:' "- Worker env: $H/proj/home/.claude/agents/analyst.md"; do
  printf '%s\n' "$v" > "$H/proj/home/DIRECTOR.md"; rm -f "$H/args"
  err=$(echo brief | hcw "$H/proj/home" we1 analyst sonnet medium 2>&1) && fail "hc-worker ran with: $v"
  [[ $err == *"missing or not executable"* || $err == *"no command"* ]] || fail "unclear refusal for $v: $err"
  [[ ! -e $H/args ]] || fail "hc ran with: $v"
done
printf -- '- Worker mode: auto\n- **Worker env:** `tools/wenv` (2026-12-03)\n' > "$H/proj/home/DIRECTOR.md"
echo brief | hcw "$H/proj/home" we2 analyst sonnet medium || fail "hc-worker refused an analyst whose Worker env succeeded"
[[ $(cat "$H/we-role") == analyst && $(cat "$H/we-cwd") == "$HOMEP" ]] || fail "Worker env ran with $(cat "$H/we-role") in $(cat "$H/we-cwd")"
launch=(); while IFS= read -r a; do [[ $a == claude ]] && break; [[ $a == env || ${#launch[@]} -gt 0 ]] && launch+=("$a"); done < "$H/args"
wenv=$(FOO=old SECRET_X=s "${launch[@]}" /usr/bin/env)
grep -q '^SECRET_X=' <<< "$wenv" && fail "Worker env's -SECRET_X was not unset"
grep -qx 'FOO=bar baz' <<< "$wenv" && grep -qx 'PIN=1' <<< "$wenv" && grep -qxF "CLAUDE_CONFIG_DIR=$H/cfg" <<< "$wenv" || fail "worker env: $(grep -E '^(FOO|PIN|CLAUDE_CONFIG_DIR)=' <<< "$wenv")"
printf -- '- Worker env: %s\n' "$WE" > "$H/proj/home/DIRECTOR.md"
echo brief | hcw "$H/proj/home" we2b analyst sonnet medium || fail "hc-worker refused an absolute Worker env path"
rm -f "$H/args"; err=$(echo brief | hcw "$H/proj/home" we3 auditor sonnet medium 2>&1) && fail "hc-worker ran a role Worker env refused with exit 2"
[[ $err == *"no login: ask the user"* ]] || fail "Worker env's message not passed on: $err"
rc=0; echo brief | hcw "$H/proj/home" we4 verifier sonnet medium 2>/dev/null || rc=$?; [[ $rc == 2 ]] || fail "a crashing Worker env did not refuse with exit 2"
echo brief | hcw "$H/proj/home" we5 tracker sonnet medium 2>/dev/null && fail "hc-worker took a Worker env line that is not KEY=VALUE or -KEY"
[[ ! -e $H/args ]] || fail "hc ran for a role Worker env refused"
echo brief | hcw "$H/proj/home" we6 builder sonnet medium || fail "hc-worker refused a role Worker env prints nothing for"
[[ $(grep -c -x -e '-u' -e 'FOO=bar baz' "$H/args") == 0 ]] || fail "builder got another role's environment: $(cat "$H/args")"
echo "Report: $HOMEP/director/reports/R-0001-x.md" | hcw "$H/proj/home" --repo ../nerea we7 infra-builder sonnet medium || fail "hc-worker --repo with a Worker env failed"
[[ $(cat "$H/we-role") == infra-builder && $(cat "$H/we-cwd") == "$HOMEP" ]] || fail "--repo did not run the home Worker env from home: $(cat "$H/we-cwd")"
rm "$H/proj/home/DIRECTOR.md"
# models: in the role's frontmatter limits the models hc-worker starts it on; DIRECTOR_MECHANICAL=1 skips the check
printf -- '---\nname: judge\nmodel: opus\nmodels: opus, claude-opus-* gpt-*   # sonnet is not listed\n---\nmodels: haiku\n' > "$H/proj/home/.claude/agents/judge.md"
cp "$H/proj/home/.claude/agents/judge.md" "$H/proj/nerea/.claude/agents/judge.md"
printf -- '---\nname: free\nmodel: opus\n---\nmodels: opus\n' > "$H/proj/home/.claude/agents/free.md"
printf -- '---\nmodels:\n  - opus\n---\n' > "$H/proj/home/.claude/agents/blocklist.md"
gate() { # gate <want rc> <hc-worker args>...: a refusal starts no terminal
  local want=$1 rc=0; shift; rm -f "$H/args"
  err=$(echo "Report: $HOMEP/director/reports/R-0001-x.md" | hcw "$H/proj/home" "$@" 2>&1 >/dev/null) || rc=$?
  [[ $rc == "$want" ]] || fail "hc-worker $*: exit $rc, want $want: $err"
  if [[ $want == 0 ]]; then [[ -e $H/args ]] || fail "hc-worker $* started nothing"; else [[ ! -e $H/args ]] || fail "hc ran for a refused model: $*"; fi
}
gate 2 mg1 judge sonnet medium
[[ $err == *"judge role may not run on sonnet"*"opus, claude-opus-* gpt-*"*DIRECTOR_MECHANICAL=1* ]] || fail "unclear model refusal: $err"
gate 2 mg2 judge haiku low
gate 0 mg3 judge opus high
gate 0 mg4 judge 'opus[1m]' high
gate 0 mg5 judge claude-opus-9 high
gate 0 mg6 judge gpt-9-codex high
gate 2 mg7 judge opus high -- --model sonnet
gate 2 mg8 judge opus high -- --model=sonnet
DIRECTOR_MECHANICAL=1 gate 0 mg9 judge sonnet medium
DIRECTOR_MECHANICAL=0 gate 2 mg10 judge sonnet medium
gate 0 mg11 free haiku low
gate 2 mg12 blocklist opus high
gate 2 --repo ../nerea mg13 judge sonnet medium
gate 0 --repo ../nerea mg14 judge opus high
unset HC_TERMINAL_ID
# herdr server backend: a tab of its own, a named agent, the brief as a prompt, the pane id in workers.tsv
printf '#!/bin/sh\nprintf "%%s\\n" "--" "$@" >> "%s/herdr.log"\ncase "$1 $2" in "tab create") echo "{\\"result\\":{\\"tab\\":{\\"tab_id\\":\\"w1:t5\\"},\\"root_pane\\":{\\"pane_id\\":\\"w1:p9\\"}}}";; "agent start") n=$(cat "%s/busy" 2>/dev/null || echo 0); if [ "$n" -gt 0 ]; then echo $((n-1)) > "%s/busy"; echo "agent_pane_busy: pane w1:p9 is not an available shell" >&2; exit 1; fi;; esac\n' "$H" "$H" "$H" > "$H/bin/herdr"; chmod +x "$H/bin/herdr"
hsw() { HERDR_ENV=1 HERDR_PANE_ID=w1:p2 HERDR_WORKSPACE_ID=w1 hcw "$@"; }
rm -f "$H/proj/home/director/workers.tsv" "$H/args"
echo brief | HERDR_ENV=1 hcw "$H/proj/sub" b builder sonnet medium 2>/dev/null && fail "hc-worker used herdr without a pane id"
echo brief | hsw "$H/proj/sub" Upper builder sonnet medium 2>/dev/null && fail "hc-worker took a name herdr refuses"
echo brief | hsw "$H/other" b builder sonnet medium 2>/dev/null && fail "hc-worker herdr ran in an untrusted folder"
[[ ! -e $H/herdr.log ]] || fail "herdr was called for a refused worker: $(cat "$H/herdr.log")"
echo "Report: $HOMEP/director/reports/R-0001-x.md" | CLAUDE_CODE_SESSION_ID=dir-sess-2 hsw "$H/proj/home" --repo ../nerea infra-builder-h infra-builder sonnet medium -- --permission-mode auto > "$H/stdout" || fail "hc-worker herdr failed"
[[ ! -e $H/args ]] || fail "hc-worker ran hc inside a herdr pane"
grep -q '"pane_id":"w1:p9"' "$H/stdout" || fail "hc-worker herdr output: $(cat "$H/stdout")"
[[ $(grep -A1 -x -- '--name' "$H/herdr.log" | tail -1) == infra-builder-h ]] || fail "herdr worker lacks --name"
has "$H/herdr.log" 'infra-builder-h'; has "$H/herdr.log" '--no-focus'; has "$H/herdr.log" '--permission-mode'; has "$H/herdr.log" 'w1:p9'
has "$H/herdr.log" "Report: $HOMEP/director/reports/R-0001-x.md"
IFS=$'\t' read -r w_t w_name w_role w_cwd w_sid w_term w_dir < "$H/proj/home/director/workers.tsv"
[[ $w_name == infra-builder-h && $w_term == w1:p9 && $w_dir == dir-sess-2 && $w_cwd == "$(cd "$H/proj/nerea" && pwd -P)" ]] || fail "workers.tsv herdr fields: $(cat "$H/proj/home/director/workers.tsv")"
grep -qxF -- "$w_sid" "$H/herdr.log" || fail "herdr worker started with another session id than workers.tsv"
# a new pane whose shell is not ready: agent start is retried; the pane closes only after the last failure
rm -f "$H/herdr.log"; echo 2 > "$H/busy"
echo brief | hsw "$H/proj/sub" busy1 builder sonnet medium 2>/dev/null || fail "hc-worker herdr gave up on a pane that was busy twice"
[[ $(grep -c -x start "$H/herdr.log") == 3 ]] || fail "herdr agent start was not retried twice: $(tr '\n' ' ' < "$H/herdr.log")"
grep -qx close "$H/herdr.log" && fail "hc-worker closed a pane it then started"
rm -f "$H/herdr.log"; echo 99 > "$H/busy"
HC_START_WAIT=2 hsw "$H/proj/sub" busy2 builder sonnet medium <<< brief 2>/dev/null && fail "hc-worker herdr started in a pane that stayed busy"
[[ $(grep -c -x start "$H/herdr.log") == 3 ]] || fail "herdr agent start was not bounded by HC_START_WAIT: $(tr '\n' ' ' < "$H/herdr.log")"
grep -qx prompt "$H/herdr.log" && fail "hc-worker prompted an agent that never started"
[[ $(grep -c -x close "$H/herdr.log") == 1 && $(grep -n -x close "$H/herdr.log" | cut -d: -f1) -gt $(grep -n -x start "$H/herdr.log" | tail -n 1 | cut -d: -f1) ]] || fail "hc-worker did not close the busy pane once at the end: $(tr '\n' ' ' < "$H/herdr.log")"
rm -f "$H/busy" "$H/herdr.log"
echo brief | HC_TERMINAL_ID=t1 hsw "$H/proj/sub" builder-y builder sonnet medium || fail "hc-worker with both set"
[[ -e $H/args ]] || fail "hc-worker did not pick hc when HC_TERMINAL_ID is set"
# Worker env on herdr: sets become --env KEY=VALUE, unsets an empty value; a refusal calls no herdr
printf -- '- Worker env: tools/wenv\n' > "$H/proj/home/DIRECTOR.md"; rm -f "$H/herdr.log"
echo brief | hsw "$H/proj/home" we8 analyst sonnet medium || fail "hc-worker herdr refused an analyst whose Worker env succeeded"
tabline=$(awk '/^--$/{n++} n==1' "$H/herdr.log" | tr '\n' '|')
for want in '|tab|create|' '|--env|SECRET_X=|' '|--env|FOO=bar baz|' '|--env|PIN=1|'; do
  [[ $tabline == *"$want"* ]] || fail "herdr tab create lacks $want: $tabline"
done
rm -f "$H/herdr.log"; echo brief | hsw "$H/proj/home" we9 auditor sonnet medium 2>/dev/null && fail "hc-worker herdr ran a refused role"
[[ ! -e $H/herdr.log ]] || fail "herdr was called for a role Worker env refused"
echo brief | hsw "$H/proj/home" we10 verifier sonnet medium 2>/dev/null && fail "hc-worker herdr ran with a crashing Worker env"
rm "$H/proj/home/DIRECTOR.md"

# director-retro, on a synthetic config dir: a director session with a subagent and a Herdr worker in another project folder
cd "$T"; RR=$T/retro-home; CFG=$T/cfg; mkdir -p "$RR/director/requests/open" "$RR/director/requests/closed" "$RR/director/reports"
touch "$RR/DIRECTOR.md"; RR=$(cd "$RR" && pwd -P)
j() { jq -nc "$@"; }
PD=$CFG/projects/$(printf '%s' "$RR" | sed 's/[^A-Za-z0-9-]/-/g'); mkdir -p "$PD/D1/subagents" "$CFG/projects/-elsewhere"
{ j '{type:"user",timestamp:"2026-11-23T10:00:00.000Z",origin:{kind:"human"},message:{content:"fix the flaky deploy, PROJ-5"}}'
  j '{type:"user",isMeta:true,message:{content:"<system-reminder>not a message</system-reminder>"}}'
  j '{type:"user",origin:{kind:"task-notification"},message:{content:"<task-notification>x</task-notification>"}}'
  j '{type:"user",origin:{kind:"human"},message:{content:"no, use the staging bucket"}}'
  j '{type:"assistant",timestamp:"2026-11-23T10:01:00.000Z",message:{content:[{type:"tool_use",id:"tu1",name:"Bash",input:{command:"~/.local/share/director/bin/req status R-0001 in-flight"}},{type:"tool_use",id:"tu2",name:"Bash",input:{command:"false"}},{type:"tool_use",id:"tu3",name:"Edit",input:{}}]}}'
  j '{type:"user",message:{content:[{type:"tool_result",tool_use_id:"tu1",content:"ok"}]}}'
  j '{type:"user",message:{content:[{type:"tool_result",tool_use_id:"tu2",is_error:true,content:"Exit code 2\nboom: no such file\nmore"}]}}'
  j '{type:"user",toolDenialKind:"automode-blocked",permissionDecision:{decision:"reject"},message:{content:[{type:"tool_result",tool_use_id:"tu3",is_error:true,content:"Permission for this action was denied by the Claude Code auto mode classifier. Reason: [Destructive]. If you have other tasks, go on."}]}}'
  j '{type:"user",isMeta:true,message:{content:"Stop hook feedback:\nYour reply is 24 lines. The full report is in x."}}'
  j '{type:"user",isMeta:true,message:{content:"Stop hook feedback:\nYour reply is 31 lines. The full report is in x."}}'
  j '{type:"system",subtype:"turn_duration",durationMs:60000,timestamp:"2026-11-23T11:30:00.000Z"}'
} > "$PD/D1.jsonl"
{ j '{type:"user",message:{content:"Investigate the cache"}}'; j '{type:"assistant",message:{content:[{type:"tool_use",id:"s1",name:"Read",input:{}}]}}'; } > "$PD/D1/subagents/agent-aa.jsonl"
echo '{"agentType":"verifier","description":"Check the PR"}' > "$PD/D1/subagents/agent-aa.meta.json"
{ j '{type:"user",message:{content:"Build the fix"}}'; j '{type:"user",isMeta:true,message:{content:"Stop hook feedback:\nWrite your full report to a file."}}'; } > "$CFG/projects/-elsewhere/W1.jsonl"
printf '2026-11-23T10:05:00Z\tbuilder-x\tbuilder\t/elsewhere\tW1\tt9\tD1\n2026-11-23T10:06:00Z\tother-w\tbuilder\t/elsewhere\tW2\tt8\tD9\n' > "$RR/director/workers.tsv"
j '{type:"user",origin:{kind:"human"},message:{content:"an older session"}}' > "$PD/D2.jsonl"; touch -t 202401010000 "$PD/D2.jsonl"
mkreq() { printf -- '---\nid: %s\ndate: 2026-11-23\nstatus: %s\nmission: %s\n%s---\n\n## Request\n%s\n\n## Addenda\n\n## Outcome\n%s\n\n## Receipts\n' "$1" "$2" "$3" "$4" "$5" "$6" > "$RR/director/requests/$7/$1.md"; }
mkreq R-0001 done m1 'owner: D1
' "fix PROJ-5 deploy" "2026-11-23: rework (builder): verify failed" closed
mkreq R-0002 open none '' "again PROJ-5, other cause" "" open
mkreq R-0003 done none 'kind: retro
' "retro" "" closed; touch -t 202501010000 "$RR/director/requests/closed/R-0003.md"
printf 'Done.\nNext time: a staging bucket name in the role file would have saved a question.\n' > "$RR/director/reports/R-0001-builder.md"
rt() { (cd "$RR" && CLAUDE_CONFIG_DIR=$CFG "$HERE/director-retro" "$@"); }
out=$(rt --session D1) || fail "director-retro failed: $out"
for want in "session D1" "transcript: $PD/D1.jsonl" "transcript: $CFG/projects/-elsewhere/W1.jsonl" "turns 1, active 1m0s, wall 1h30m" 'user messages (2):' '- fix the flaky deploy, PROJ-5' '- no, use the staging bucket' 'tools: Bash×2 Edit×1' \
  'failed tool calls (1):' '- Bash: Exit code 2 | boom: no such file' 'denied (1):' '- Edit: auto mode: Reason: [Destructive].' 'stop hook blocks (2):' 'Your reply is N lines. The full report is in x. ×2' \
  '### subagent verifier: Check the PR' '- Investigate the cache' '### herdr worker builder-x (builder, t9' '- Build the fix' 'Write your full report to a file.' \
  'R-0001  done' 'rework=1' 'R-0002' 'PROJ-5: R-0001, R-0002' 'R-0001-builder Next time: a staging bucket name' '## req stats'; do
  grep -qF -- "$want" <<< "$out" || fail "director-retro output lacks: $want
$out"
done
grep -qF 'not a message' <<< "$out" && fail "director-retro showed a system reminder as a user message"
grep -qF 'task-notification' <<< "$out" && fail "director-retro showed a task notification as a user message"
grep -qF 'other-w' <<< "$out" && fail "director-retro listed another director's worker"
grep -qF 'an older session' <<< "$out" && fail "director-retro read a session outside its scope"
# the current session is the default scope
out=$(CLAUDE_CODE_SESSION_ID=D1 rt) || fail "default scope failed"; grep -qF 'director session D1' <<< "$out" || fail "default scope is not the current session"
rt > /dev/null 2>&1 && fail "director-retro ran with no scope"
out=$(rt --help); grep -qF -- '--since-last' <<< "$out" && grep -qF 'Usage: director-retro' <<< "$out" || fail "director-retro --help: $out"
grep -q '^set -' <<< "$out" && fail "director-retro --help printed code"
rt --session NOPE > /dev/null 2>&1 && fail "director-retro accepted a session with no transcript"
# limits: messages cut, and the output says so
out=$(rt --session D1 --msgs 1 --clip 12); grep -qF 'user messages (2), first 1:' <<< "$out" || fail "--msgs did not bound messages: $out"
grep -qF -- '- fix the flak…' <<< "$out" || fail "--clip did not cut: $out"
# a mission, a theme, and everything since the last retro
out=$(rt --mission m1) || fail "--mission failed"; grep -qF 'director session D1' <<< "$out" || fail "--mission missed the session that owns its request"
out=$(rt --theme 'other CAUSE') || fail "--theme failed"; grep -qF 'R-0002' <<< "$out" || fail "--theme missed a request"
rt --mission nothing > /dev/null 2>&1 && fail "--mission with no request succeeded"
out=$(rt --since-last) || fail "--since-last failed: $out"
grep -qF 'retro R-0003 closed' <<< "$out" || fail "--since-last did not name the retro: $out"
grep -qF 'director session D1' <<< "$out" || fail "--since-last missed a session after the retro"
grep -qF 'an older session' <<< "$out$(grep -F 'director session D2' <<< "$out")" && fail "--since-last read a session before the retro"
out=$(rt --since 2025-06-01) || fail "--since failed"; grep -qF 'director session D1' <<< "$out" || fail "--since missed a session"
rm "$RR/director/requests/closed/R-0003.md"
rt --since-last > /dev/null 2>&1 && fail "--since-last worked with no retro request"
# a transcript it cannot read does not stop the digest
echo 'not json' > "$PD/D3.jsonl"; out=$(rt --session D3) || fail "director-retro died on a broken transcript"; grep -qF 'could not read' <<< "$out" || fail "broken transcript not reported: $out"
rm "$PD/D3.jsonl"
# director-audit finds the latest session of the current directory through the shared lookup
out=$(cd "$RR" && CLAUDE_CONFIG_DIR=$CFG "$HERE/director-audit" 2>&1) || fail "director-audit found no session: $out"
grep -qF 'session: ' <<< "$out" || fail "director-audit output: $out"
(cd "$RR" && CLAUDE_CONFIG_DIR=$T/nocfg "$HERE/director-audit" > /dev/null 2>&1) && fail "director-audit ran with no session"

# retire in Herdr: kills the worker's own terminal, not another director's, not one still live on another open request; no hc, no change
K=$T/kill; mkdir -p "$K/bin"
cat > "$K/bin/hc" <<'FAKE'
#!/bin/sh
case $1 in
  ls) echo '{"terminals":[{"address":"t1","name":"kw-a","parent":"t9"},{"address":"t2","name":"kw-b","parent":"t5"},{"address":"t3","name":"kw-c","parent":"t9"},{"address":"t4","name":"kw-d","parent":"t9"}]}' ;;
  kill) echo "$2" >> "$HC_CALLS"; [ "$2" = t4 ] && exit 1 ;;
esac
exit 0
FAKE
chmod +x "$K/bin/hc"
export HC_CALLS=$K/calls; : > "$HC_CALLS"
ka=$(echo kill-a | req new); kb=$(echo kill-b | req new)
req worker "$ka" kw-a kw-b kw-c kw-d kw-none > /dev/null; req worker "$kb" kw-c > /dev/null
out=$(HC_TERMINAL_ID=t9 PATH=$K/bin:$PATH req worker "$ka" --retire kw-a kw-b kw-c kw-d kw-none 2>&1)
grep -qF 'stopped kw-a (t1)' <<< "$out" || fail "retire did not stop its own terminal: $out"
grep -qF 'kw-b' <<< "$(grep stopped <<< "$out")" && fail "retire stopped another director's terminal: $out"
grep -qF 'stopped kw-c' <<< "$out" && fail "retire stopped a worker live on another request: $out"
grep -qF 'warning: could not stop kw-d (t4)' <<< "$out" || fail "a failed kill was not a warning: $out"
grep -qF 'kw-none' <<< "$(grep -E 'stopped|warning' <<< "$out")" && fail "retire reported a worker with no terminal: $out"
[[ $(tr '\n' ' ' < "$HC_CALLS") == "t1 t4 " ]] || fail "hc kill calls: $(cat "$HC_CALLS")"
has director/requests/open/$ka.md 'retired: [kw-a, kw-b, kw-c, kw-d, kw-none]'
: > "$HC_CALLS"; ka2=$(echo kill-a2 | req new); req worker "$ka2" kw-a > /dev/null
PATH=$K/bin:$PATH req worker "$ka2" --retire kw-a > /dev/null   # HC_TERMINAL_ID unset: outside Herdr
[[ ! -s $HC_CALLS ]] || fail "retire called hc outside Herdr"
ka3=$(echo kill-a3 | req new); req worker "$ka3" kw-a > /dev/null
HC_TERMINAL_ID=t9 PATH=$NOHC req worker "$ka3" --retire kw-a | grep -q 'retired: \[kw-a\]' || fail "retire failed with no hc on PATH"

# closing drops the approvals scoped only to that request; req tidy drops those of requests closed earlier and lists dangling work
cd "$T"
tq=$(echo tidy-q | req new --mission ship); tr=$(echo tidy-r | req new --mission ship); ts=$(echo tidy-s | req new)
cat > DIRECTOR.md <<EOF
## Standing approvals
- Merge q — scope: $tq — until: $tq closes (2026-11-01)
- Merge q and r — scope: $tq, $tr — until: $tr closes (2026-11-01)
- Release q — scope: $tq — until: the user revokes it (2026-11-01)
- Old one — scope: R-0098 — until: R-0098 closes or the user revokes it (2026-11-01)
- Publish Artifacts — scope: this workspace — until: the user revokes it (2020-01-01)
## Missions
- ship (PROJ-1): goal ...
- **empty** (PROJ-2): goal ...
EOF
rm -f director/dropped-approvals.md
out=$(req status "$tq" "done" "shipped")
grep -qF "dropped approval: - Merge q — scope: $tq" <<< "$out" || fail "close did not drop its approval: $out"
grep -qE 'Merge q and r|Release q|Old one' <<< "$out" && fail "close dropped a shared, revoke-only or other request's approval: $out"
grep -qF 'Merge q —' DIRECTOR.md && fail "dropped approval still in DIRECTOR.md"
for s in 'Merge q and r' 'Release q' 'Old one' 'Publish Artifacts' '## Missions'; do has DIRECTOR.md "$s"; done
has director/dropped-approvals.md "- $(date +%F): - Merge q — scope: $tq"
out=$(req lint || true)
grep -qF "scoped to closed $tq runs until revoked: ask the user" <<< "$out" || fail "lint missed a revoke-only approval of a closed request: $out"
mkdir -p tbin; cat > tbin/gh <<'GH'
#!/usr/bin/env bash
case $3 in */pull/1) echo "PR merged 2026-12-01: done one" ;; */pull/2) echo "PR closed: dropped" ;; *) echo "PR open: still going" ;; esac
GH
chmod +x tbin/gh
req receipt "$ts" https://github.com/acme/app/pull/1 https://github.com/acme/app/pull/2 https://example.com/notes > /dev/null
req receipt "$tr" https://github.com/acme/app/pull/1 https://github.com/acme/app/pull/3 > /dev/null
touch -t 202601010000 "director/requests/open/$tr.md" "director/requests/open/$ts.md"
# a request touched in the last day is active: not listed as finished, however done its receipts look
tn=$(echo tidy-n | req new); req receipt "$tn" https://github.com/acme/app/pull/1 > /dev/null
out=$(PATH=$T/tbin:$PATH req tidy)
grep -qF 'dropped approval: - Old one — scope: R-0098' <<< "$out" || fail "tidy did not drop an approval of an earlier-closed request: $out"
grep -qE 'Merge q and r|Release q' <<< "$out" && fail "tidy dropped a shared or revoke-only approval: $out"
has director/dropped-approvals.md "- $(date +%F): - Old one"
grep -qF "looks finished: $ts (2 receipts done): tidy-s" <<< "$out" || fail "tidy missed a request whose receipts are all done: $out"
grep -qF "looks finished: $tr" <<< "$out" && fail "tidy called a request with an open PR finished: $out"
grep -qF "looks finished: $tn" <<< "$out" && fail "tidy listed a request touched in the last day: $out"
touch -t 202601010000 "director/requests/open/$tn.md"
PATH=$T/tbin:$PATH req tidy | grep -qF "looks finished: $tn (1 receipts done)" || fail "tidy missed a finished request once a day old"
grep -qF "mission ship: open requests untouched over 14 days: $tr" <<< "$out" || fail "tidy missed a stale mission: $out"
grep -qF 'mission empty: no open request' <<< "$out" || fail "tidy missed a mission with no open request: $out"
[[ -f director/requests/open/$ts.md && -f director/requests/open/$tr.md ]] || fail "tidy closed a request"
out=$(PATH=$T/tbin:$PATH req tidy); grep -q 'dropped' <<< "$out" && fail "a second tidy dropped more: $out"

# real approval shapes: the house "(date given, R-id)" parenthesis, "until revoked" with no colon, an until naming an open request
c1=$(echo shape-1 | req new); c2=$(echo shape-2 | req new); c3=$(echo shape-3 | req new); c4=$(echo shape-4 | req new)
for c in "$c1" "$c2" "$c3"; do req status "$c" "done" "x" > /dev/null; done
echo posture | req new --mission security_posture > /dev/null
cat > DIRECTOR.md <<EOF2
## Standing approvals
- Worker mode: auto (2026-12-01: "I did click auto-mode")
- K1 house paren — scope: $c1 — until: the user revokes it (2026-12-03, R-0087)
- K2 no colon — scope: $c2 — until revoked (2026-12-03, R-0087)
- K2b no colon, no id — scope: $c2 — until revoked (2026-12-03)
- K3 until-revoke + dated (2026-12-03): scope: $c3 until revoked
- K4 until names an open request — scope: $c1 — until: $tr closes (2026-11-01)
- K5 Bruno — scope: $c1 — until: Bruno revokes it (2026-11-24, widened to this through 2026-11-27; full history in director/DIRECTOR.md.bak-2026-12-03)
- K6 operators rotate keys — until revoked (2026-12-03, R-0087)
- D1 closes or revokes — scope: $c2 — until: $c2 closes or the user revokes it (2026-11-19).
- D2 plain close — scope: $c3 — until: $c3 closes (2026-12-07: "yes")
- D3 closing request — scope: $c4 — until: $c4 closes (2026-12-07)
## Missions
- security_posture (SEC-1): goal ...
EOF2
cp DIRECTOR.md "$T/shapes.md"; rm -f director/dropped-approvals.md
out=$(PATH=$T/tbin:$PATH req tidy)
[[ $(grep '^dropped approval: ' <<< "$out" | cut -c21-22 | tr -d '\n') == D1D2 ]] || fail "tidy should drop exactly D1 and D2 of the real shapes: $out"
for s in K1 K2 K2b K3 K4 K5 K6 D3; do has DIRECTOR.md "- $s "; done
grep -q 'mission security' <<< "$out" && fail "tidy cut a mission name at _: $out"
# a log that can't be written leaves DIRECTOR.md as it was, under req tidy and under req status
cp "$T/shapes.md" DIRECTOR.md; rm -f director/dropped-approvals.md; mkdir director/dropped-approvals.md
PATH=$T/tbin:$PATH req tidy > /dev/null 2>&1 && fail "tidy succeeded with an unwritable log"
cmp -s DIRECTOR.md "$T/shapes.md" || fail "tidy changed DIRECTOR.md with an unwritable log"
req status "$c4" "done" "x" > /dev/null 2>&1 && fail "close succeeded with an unwritable log"
has DIRECTOR.md '- D3 '
rmdir director/dropped-approvals.md
# the receipt lookups run without the store lock
mkdir -p tbin2; cat > tbin2/gh <<GH
#!/usr/bin/env bash
echo called >> "$T/ghcalls"; [[ -d $T/director/requests/.lock ]] && echo locked >> "$T/lockseen"
echo "PR merged 2026-12-01: x"
GH
chmod +x tbin2/gh; rm -f "$T/lockseen" "$T/ghcalls"
PATH=$T/tbin2:$PATH req tidy > /dev/null
[[ -s $T/ghcalls ]] || fail "the lock test looked up no receipt"
[[ ! -f $T/lockseen ]] || fail "tidy held the store lock during receipt lookups"
[[ ! -d director/requests/.lock ]] || fail "tidy left the lock behind"

# a lookup that hangs is cut off; a worker that dies makes tidy list nothing, not a wrong list; no stop dir is left behind
mkdir -p tbin3 tmpd; cat > tbin3/gh <<'GH'
#!/usr/bin/env bash
case $3 in
  */pull/9) exec sleep 30 ;;
  */pull/8) p=$PPID; until [[ $(ps -o command= -p "$(ps -o ppid= -p "$p" | tr -d ' ')") == xargs* ]]; do p=$(ps -o ppid= -p "$p" | tr -d ' '); done; kill -9 "$p"; sleep 5 ;;
  *) echo "PR merged 2026-12-01: x" ;;
esac
GH
chmod +x tbin3/gh
th=$(echo tidy-h | req new); req receipt "$th" https://github.com/acme/app/pull/9 > /dev/null
touch -t 202601010000 "director/requests/open/$th.md"
start=$SECONDS
out=$(TMPDIR=$T/tmpd REQ_LOOKUP_TIMEOUT=1 PATH=$T/tbin3:$PATH req tidy 2>&1)
(( SECONDS - start < 20 )) || fail "tidy waited for a hanging lookup"
grep -qF "looks finished: $th" <<< "$out" && fail "tidy listed a request whose lookup timed out: $out"
grep -qF "looks finished: $ts" <<< "$out" || fail "tidy missed a finished request next to a timed out one: $out"
[[ -z $(ls tmpd) ]] || fail "tidy left its stop dir behind: $(ls tmpd)"
td=$(echo tidy-d | req new); req receipt "$td" https://github.com/acme/app/pull/8 https://github.com/acme/app/pull/1 > /dev/null
touch -t 202601010000 "director/requests/open/$td.md"
out=$(TMPDIR=$T/tmpd REQ_LOOKUP_TIMEOUT=1 PATH=$T/tbin3:$PATH req tidy 2>&1)
grep -q 'looks finished' <<< "$out" && fail "tidy listed requests after a lookup worker died: $out"
grep -qF 'did not finish' <<< "$out" || fail "tidy did not say a lookup worker died: $out"
req status "$td" done x > /dev/null
TMPDIR=$T/tmpd REQ_LOOKUP_TIMEOUT=30 PATH=$T/tbin3:$PATH perl -e 'setpgrp; exec @ARGV' "$HERE/req" tidy > /dev/null 2>&1 &
sleep 3; kill -INT -- "-$!"; wait "$!" 2>/dev/null || true; sleep 1
[[ -z $(ls tmpd) ]] || fail "an interrupted tidy left its stop dir behind: $(ls tmpd)"
req status "$th" done x > /dev/null

# retire-finished (the SessionEnd hook): this session's done/idle workers are retired and their panes closed; working, blocked,
# live-on-another-session's-request and other sessions' workers stay; a session without workers does nothing
mkdir -p "$T/xbin"
printf '#!/bin/sh\necho "$@" >> "%s/xherdr.log"\n[ "$1 $2" = "agent list" ] && cat "%s/agents.json"\nexit 0\n' "$T" "$T" > "$T/xbin/herdr"; chmod +x "$T/xbin/herdr"
agent() { printf '{"agent_status":"%s","pane_id":"%s"}' "$1" "$2"; }
printf '{"result":{"agents":[%s]}}' "$(agent done w8:1),$(agent idle w8:2),$(agent working w8:3),$(agent blocked w8:4),$(agent done w8:5),$(agent done w8:6),$(agent done w8:8)" > "$T/agents.json"
ra=$(echo a | CLAUDE_CODE_SESSION_ID=sess-d req new); rb=$(echo b | CLAUDE_CODE_SESSION_ID=sess-x req new)
req worker "$ra" wdone widle wwork wblock wshared wgone > /dev/null
req worker "$rb" wshared wforeign > /dev/null
printf 't\twdone\tbuilder\t/x\ts\tw8:1\tsess-d\nt\twidle\tbuilder\t/x\ts\tw8:2\tsess-d\nt\twwork\tbuilder\t/x\ts\tw8:3\tsess-d\nt\twblock\tbuilder\t/x\ts\tw8:4\tsess-d\nt\twshared\tbuilder\t/x\ts\tw8:5\tsess-d\nt\twfree\tbuilder\t/x\ts\tw8:6\tsess-d\nt\twgone\tbuilder\t/x\ts\tw8:7\tsess-d\nt\twforeign\tbuilder\t/x\ts\tw8:8\tsess-x\n' >> director/workers.tsv
rf() { HERDR_ENV=1 CLAUDE_CODE_SESSION_ID=$1 PATH=$T/xbin:$PATH req retire-finished; }
out=$(rf sess-d)
for p in w8:1 w8:2 w8:6; do grep -q "pane close $p" "$T/xherdr.log" || fail "finished worker's pane $p not closed: $(cat "$T/xherdr.log")"; done
for p in w8:3 w8:4 w8:5 w8:7 w8:8; do grep -q "pane close $p" "$T/xherdr.log" && fail "closed pane $p, which must stay"; done
has "director/requests/open/$ra.md" 'retired: [wdone, widle]'
grep -q 'kept wwork (w8:3): working' <<< "$out" || fail "working worker not reported: $out"
grep -q 'kept wblock (w8:4): blocked' <<< "$out" || fail "blocked worker not reported: $out"
grep -q 'kept wshared (w8:5): live on a request another session owns' <<< "$out" || fail "shared worker not reported: $out"
has director/retire-on-exit.log "session sess-d"; has director/retire-on-exit.log 'closed wfree (w8:6)'
# no workers for the session, outside the server, or in the app: nothing runs and nothing is written
: > "$T/xherdr.log"; l=$(wc -c < director/retire-on-exit.log)
[[ -z $(rf sess-none) ]] || fail "a session without workers printed something"
[[ -z $(CLAUDE_CODE_SESSION_ID=sess-d PATH=$T/xbin:$PATH req retire-finished) ]] || fail "ran outside the Herdr server"
[[ -z $(HC_TERMINAL_ID=t1 rf sess-d) ]] || fail "ran in the Herdr app"
[[ ! -s $T/xherdr.log && $(wc -c < director/retire-on-exit.log) == "$l" ]] || fail "a no-op called herdr or wrote the log: $(cat "$T/xherdr.log")"
# a herdr that cannot list agents is logged and closes nothing
printf '#!/bin/sh\necho down >&2\nexit 1\n' > "$T/xbin/herdr"
rf sess-d > /dev/null 2>&1
grep -q 'herdr agent list failed' director/retire-on-exit.log || fail "failed agent list not logged"

echo "all tests passed"
