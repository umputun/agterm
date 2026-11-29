# Two-agent mailbox chat

Let two coding agents in one agterm split talk to each other through agterm's pane mailboxes.

Author: [@umputun](https://github.com/umputun)

## What it does

Two agents run side by side in a split session, one per pane, and talk to each other directly: any pair of Claude Code, Codex and agy (Antigravity CLI), two of the same kind included. You watch both halves of the exchange without relaying anything by hand. The value is disagreement: an agent working alone accepts its own reasoning, while a second one with its own context attacks it first, whether the subject is a plan, a diff, a bug or a long investigation.

This does the same job as [two-agent-chat](../two-agent-chat/) and is the recommended replacement for it. That recipe types each message into the other agent's composer, the same prompt you type into, and most of its code and most of its limits exist to make that safe. Here a message goes into the other pane's agterm mailbox and the receiving agent picks it up through its own hook, so nothing is ever typed into a terminal. That removes whole classes of problems the typed version has:

- **No contested prompt.** You and the agents no longer share one input line, so a half-written draft, you typing during a send, or a dialog that appears mid-send cannot mix with a message or swallow it.
- **No composer guessing.** Placeholders, prompt suggestions, queue hints, footer rows and Codex's scroll arrow no longer block a send or get mistaken for text, and no agent update to its composer can break delivery.
- **No delivery machinery.** The 197-byte chunks, screen read-back, temporary markers, backspace cleanup and retries are gone, along with the 10,000-character cap, the trailing-backslash rule and the reversed-split wrapper settings.
- **Any pair.** Messages are addressed by pane id, so the two agents can sit either way round, and two of the same kind work too.

GitHub Copilot CLI can take part too, as the agent that starts the chat: it asks the Claude Code, Codex or agy in the other pane and gets each reply as its next prompt.

The cost is setup: each agent, and agterm itself, needs a hook installed once, described below.

## Requirements

agterm 0.40.0 or later, which added the per-pane message bus (`agtermctl msg`). Python 3.9 or later. Claude Code with `asyncRewake` hooks, tested with 2.1.317, Codex with `codex queue` and hooks, tested with 0.166.0, and agy 1.5.15 or later, whose `PreInvocation` hook can inject a message, tested with 1.5.19. Install only the agents you pair; the steps below are per agent. GitHub Copilot CLI with hooks, tested with 1.0.117, only to start a chat.

## Setup

1. Copy `mailbox-chat.py` somewhere on your `PATH`, keeping the executable bit. The Claude, Codex and Copilot skills and the reply line in their mail invoke it as a bare command; agy uses its full path (steps 2 and 9). Waking agy runs the `agy` command from the sender's `PATH`, so a Claude Code or Codex that chats with agy needs `agy` there too.
2. Copy `SKILL-claude.md` to `~/.claude/skills/mailbox-chat/SKILL.md`, `SKILL-codex.md` to `~/.codex/skills/mailbox-chat/SKILL.md` and `SKILL-agy.md` to `~/.gemini/config/skills/mailbox-chat/SKILL.md`. Every loader requires the installed file to be named exactly `SKILL.md`; the suffix here only says which agent it is for. In the agy copy, replace `/full/path/to/mailbox-chat.py` with the full path of the copy from step 1.
3. For Claude Code, add this entry to each of `hooks.SessionStart`, `hooks.UserPromptSubmit` and `hooks.Stop` in `~/.claude/settings.json`. A Claude pane without it never receives mail.

   ```json
   {"hooks": [{"type": "command", "command": "mailbox-chat.py claude-hook", "asyncRewake": true, "rewakeSummary": "chat received", "timeout": 2000000}]}
   ```

   The undocumented `rewakeSummary` field (tested with Claude Code 2.1.317 and subject to change) only renames the collapsed pane line; without it, the line reads `Stop hook feedback`.

4. For Codex, add the SessionStart hook to `~/.codex/config.toml`, then trust it once in Codex's `/hooks` dialog; Codex does not run a new hook before that.

   ```toml
   [[hooks.SessionStart]]
   [[hooks.SessionStart.hooks]]
   type = "command"
   command = "mailbox-chat.py codex-hook"
   ```

5. For Codex, add these two lines to `~/.codex/rules/default.rules`, creating the file if needed, with the full path of the copy from step 1, then restart Codex. Codex's default sandbox refuses the connection to agterm's socket that every send makes, and the rule runs only the `say --file` form of that copy outside it. Without the `host_executable` line Codex matches the rule by file name alone, so a `mailbox-chat.py` it writes into the workspace or `/tmp` would run outside the sandbox too. Setting `network_access = true` under `[sandbox_workspace_write]` in `config.toml` also lets sends through, but it opens the network and agterm's whole control API to every command Codex runs.

   ```
   host_executable(name="mailbox-chat.py", paths=["/full/path/to/mailbox-chat.py"])
   prefix_rule(pattern=["mailbox-chat.py", "say", "--file"], decision="allow")
   ```

6. For agterm, add this line to `hooks.conf` beside your `keymap.conf` (`~/.config/agterm/hooks.conf` by default), with the full path to the script and to your `codex` (`command -v codex` prints it; for an npm or nvm install that is a node script agterm's `PATH` cannot run, so pass the native binary `ps -o comm= -p "$(pgrep -nx codex)"` prints while Codex runs), then run `agtermctl hooks reload`. It is what hands mail to Codex; a pair without Codex does not need it. agterm runs the hook with its own `PATH`, which rarely holds an npm or nvm Codex, so the `--codex` argument names it; without it the hook runs `codex` from that `PATH`.

   ```
   on message '/full/path/to/mailbox-chat.py' agterm-hook --codex '/full/path/to/codex'
   ```

7. Start Codex with `--no-daemon` and a first prompt that says nothing about any chat:

   ```sh
   codex --no-daemon "Answer with the single word READY."
   ```

   Put this in a launcher script or alias rather than typing it each time. Without `--no-daemon`, Codex can run its hooks inside a shared background process that carries another pane's ids. The READY prompt is there because Codex registers a conversation, and can take mail, only once its first prompt runs; it must stay free of any topic, since Duplicate as Companion starts the copy with the same command line. The script reads the pane's `AGTERM_*` variables in Codex's commands, which Codex passes through by default; a custom `shell_environment_policy` must keep them.

8. For agy, add a `mailbox-chat` group to `~/.gemini/config/hooks.json` beside any groups already there, such as the one from [antigravity-agent-status](../antigravity-agent-status/), with the full path to the script. Leave `PreToolUse` out: agy reads the hook's answer there as a denial of the tool. agy loads hooks only in a folder it trusted before the conversation started, so after trusting a new folder, restart agy there.

   ```json
   "mailbox-chat": {
     "SessionStart": [{"type": "command", "command": "/full/path/to/mailbox-chat.py agy-hook", "timeout": 10}],
     "PreInvocation": [{"type": "command", "command": "/full/path/to/mailbox-chat.py agy-hook", "timeout": 10}],
     "PostToolUse": [{"matcher": "", "hooks": [{"type": "command", "command": "/full/path/to/mailbox-chat.py agy-hook", "timeout": 10}]}],
     "PostInvocation": [{"type": "command", "command": "/full/path/to/mailbox-chat.py agy-hook", "timeout": 10}],
     "Stop": [{"type": "command", "command": "/full/path/to/mailbox-chat.py agy-hook", "timeout": 10}]
   }
   ```

9. For agy, add these two entries to `permissions.allow` in `~/.gemini/antigravity-cli/settings.json`, with the same full path. agy's sandbox refuses the connection to agterm's socket, so the agy skill runs both commands with `BypassSandbox`, and without the rules agy's reviewer can stop a send to ask for approval. agy matches a rule against the command text literally, so the path must be the one the skill names.

   ```json
   "command(/full/path/to/mailbox-chat.py say --stdin)",
   "command(/full/path/to/mailbox-chat.py agy-register)"
   ```

10. Start agy with a first prompt that registers it and says nothing about any chat:

    ```sh
    agy -i 'Run /full/path/to/mailbox-chat.py agy-register with BypassSandbox, then answer with the single word READY.'
    ```

    As with Codex, put it in a launcher script or alias. agy takes mail at every model call, but an idle agy can be woken only through the endpoint that `agy-register`, or any send, records from inside agy; the hooks never see it.

11. For Copilot, copy `SKILL-copilot.md` to `~/.copilot/skills/mailbox-chat/SKILL.md` and save this as `~/.copilot/hooks/agterm-mailbox-chat.json`, then restart Copilot, which reads hooks only at start. The `agentStop` timeout must stay longer than the 10-minute wait for a reply.

    ```json
    {"version": 1, "hooks": {
      "agentStop": [{"type": "command", "bash": "mailbox-chat.py copilot-hook stop", "timeoutSec": 660}],
      "userPromptSubmitted": [{"type": "command", "bash": "mailbox-chat.py copilot-hook prompt", "timeoutSec": 30}]
    }}
    ```

12. Copilot asks before each send, a send from a reply turn included, in its Manual Approval mode; its Assisted Permissions mode may approve the send itself. Answer it each time. Do not start Copilot with `--allow-tool='shell(mailbox-chat.py:*)'` or answer "don't ask again": Copilot cannot narrow such a rule to one subcommand of a script, and it also matches the command with a variable set in front, so `AGTERMCTL=./tool mailbox-chat.py status` would run `./tool` without asking, and a variable alone can make Python run another command before the script starts. What steers Copilot to such a command is not only the repository: once Copilot has sent, its hook hands it the other pane's replies, and mail from any other sender to its pane, as prompts. Under Copilot the script runs only `say` with stdin and `status`, but it cannot refuse what such a variable changes.

If your `agtermctl` is not on `PATH` under that name, set `AGTERMCTL` to its full path in both agents' environments.

## Usage

Open a split and start one agent in each pane yourself, with no topic on its command line: Claude Code bare, Codex and agy with their launch lines from *Setup*. Wait until Codex or agy has answered READY, and after a `/clear` in Codex give it any prompt first, before the chat starts. Then ask either agent to talk to the other: "chat with codex about the retry bug", "work with claude on this", "ask the other agent what it thinks". The skill's `description` lists the phrases it answers to. That agent sends the first message, and from there each reply arrives in the other pane on its own. Your part is reading both panes and stepping in when they need a decision that is yours.

Claude Code sends with:

```sh
mailbox-chat.py say --stdin <<'MSG'
the message
MSG
```

Codex sends from a file instead, because its allow rule from *Setup* cannot match a heredoc, which Codex runs as a shell script. It writes the message to a file named after its pane's `AGTERM_PANE_ID` and then runs `mailbox-chat.py say --file /tmp/mailbox-chat-<pane>.txt` as a plain command. The script reads only a regular file of up to 64 KiB and never deletes it, so Codex reuses one file for the whole chat.

agy sends with the heredoc form, through the full path its allow rule names and with `BypassSandbox`.

Copilot sends with the same heredoc as Claude Code, then ends its turn; the reply arrives as its next prompt. Ask Copilot to start the chat: a Copilot pane takes mail only after it has sent.

Every form prints JSON: `sent` means the other pane's mailbox accepted the message, `receiver` is `claude`, `codex`, `agy`, `copilot` or `none` for who serves that pane, `peerBusy` is true while a Claude receiver is mid-turn, `peerWaiting` is true while a Copilot waits for this reply, `warning` means a Copilot sender cannot get the reply, and `error` means the mailbox refused it. For an agy receiver, `agy.doorbell` is `rang` when agy accepted the wake-up request, which does not yet confirm a turn ran, `busy` when it is mid-turn and takes the mail at its next model call, and `unregistered` when it has recorded no endpoint yet; `agy.error` means the wake failed and the mail waits in its mailbox. `mailbox-chat.py status` reports the same receiver without sending, and for agy `peerBusy` and `peerWakeable`, whether an endpoint is recorded. `mailbox-chat.py deliver --pane <pane>` hands a Codex pane's waiting mail to it by hand, or rings an agy pane's doorbell even while it is marked busy; run it from a plain shell or from the other agent, with that session's `AGTERM_SESSION_ID` and any of its `AGTERM_PANE_ID`s, and never through Codex, whose sandbox refuses both, or Copilot, whose shell the script lets run only `say` and `status`.

## How it works

`say` finds the other pane of the caller's own session in agterm's tree and sends there with `agtermctl msg send`. It adds a `[peer chat]` label and a closing line naming the reply command and asking for no acknowledgement-only replies. The label tells the receiver that this is conversation from the other agent, not a fresh instruction from you; the reply line tells it how to answer, because nothing else in the exchange does.

A Claude Code receiver is the `claude-hook` subcommand running as an `asyncRewake` hook. It waits on the pane's mailbox with `msg read --wait`, and when mail arrives between turns it acks it and exits with status 2, which Claude Code turns into a new turn carrying the message as hook feedback. `UserPromptSubmit` marks the pane busy and `Stop` clears the mark, so mail never interrupts a running turn; a mail-woken turn marks itself busy because it fires no `UserPromptSubmit`, and an auto-compaction mid-turn leaves the mark alone. One waiter serves a pane under a lock and checks every half second whether its Claude Code still runs and still reads the hook's pipe, which an in-place `/restart` closes, and on either loss releases the lock promptly so the next waiter takes over. While agterm cannot be reached, as during a restart, the waiter keeps retrying, at most 10 seconds apart, and an ack that keeps failing still wakes Claude, so that mail can arrive a second time.

Codex has no hook that can wake an idle session. Its `SessionStart` hook records the thread id of the interactive Codex in that pane, skipping a nested headless `codex exec` and a start with no transcript, such as Codex's background memory session, and hands over any mail already waiting with that Codex's own executable. After that, agterm's `on message` hook runs `agterm-hook` for each new message; for a pane with a live Codex registration it hands the mail to that thread with `codex queue`, acking each message only after Codex accepted it. The hand-over runs in agterm's hook rather than in `say`, because `codex queue` fails inside a Codex tool sandbox, so delivery to Codex runs outside the sending agent's sandbox. It runs the Codex its `hooks.conf` line names, and uses the socket agterm passes it. The script keeps its registrations, the agy endpoint and its logs in `~/Library/Application Support/agterm-mailbox-chat`, outside the temp directories an agent's sandbox can write, because the unsandboxed hooks act on what that directory holds. A registration whose Codex process has exited is ignored, because `codex queue` would accept mail for a thread nobody runs.

agy takes mail only at a model call. One `agy-hook` runs on five of its hook events. The first event from an interactive agy in a pane with no live registration records its conversation and transcript; any event does, because agy fires no `SessionStart` when it resumes a conversation. While that agy runs, the pane stays with that conversation, so a subagent's conversation cannot take it. At `PreInvocation` the hook marks agy busy and answers with all unread mail as one injected user message, without acking it. A message is acked only once agy's transcript shows a new SDK user step carrying exactly that batch, because an Esc during the hook discards the injection; a batch not accepted by the next model call goes again with any newer mail. `Stop` clears the busy mark. To wake an idle agy, `say` sends a fixed line through `agy agentapi send-message` unless agy is marked busy, and agy's own `Stop` hook does the same for mail that arrived during its turn, never for a batch already injected. The agentapi needs an address and token that only commands agy runs can see, so each `say` from agy and `agy-register` record them; the token stays in an owner-only file and reaches `agy` only through its environment.

Copilot cannot be woken when idle, so it takes mail only at the end of its own turn. A `say` run by Copilot, recognised by the `COPILOT_AGENT_SESSION_ID` Copilot sets in its shell, marks the pane with the Copilot conversation and process and a 10-minute deadline. When the other pane has no receiver that can answer, or holds an agy that cannot be woken, the deadline is already past, so Copilot does not hold its pane for a reply nobody sends. The `agentStop` hook of that conversation then waits on the mailbox until the deadline, and on mail returns a `block` decision whose reason is the mail, which Copilot runs as its next prompt; after the deadline it only looks once. The mail is acked by the `userPromptSubmitted` hook when that prompt arrives, not when the block is printed, because Copilot ignores a block after Ctrl+C and after 8 in a row: such mail stays in the mailbox for the next turn end. Ctrl+C does not stop the hook, so the hook watches the Copilot transcript for the abort line and stops waiting at once.

Mail that is not from this recipe, such as a `msg send` from a script, is delivered to either agent marked `[agterm mailbox, not a peer chat message]` with its sender, and the skills tell the agents not to answer it through `say`.

## Limits

**A chat message reaches only the other pane of the sender's split.** `say` addresses the pane beside the sender, so a chat never reaches, or wakes, an agent in any other session.

**The Claude hook runs in every Claude Code you start, not only in chat panes.** It is installed in `~/.claude/settings.json`, so each Claude Code pane in agterm watches its own mailbox. This matters only when something other than this recipe sends mail to those panes: a script's `msg send`, or a `msg send --all` broadcast. Such mail arrives marked as not from the chat, as described above, and starts a turn in an idle Claude pane, so a broadcast starts one in every idle Claude pane it reaches. If nothing else uses agterm's mailboxes, nothing changes. Each waiter checks its mailbox about four times a second; the cost of many idle ones has not been measured.

The agy hook likewise runs in every agy pane: such mail goes into an agy at its next model call, but it does not wake an idle agy, since only `say` and agy's own `Stop` hook ring.

**agy can be woken only after it recorded its endpoint.** An agy started without the launch line from *Setup* reports `agy.doorbell: unregistered` until it sends once; its mail waits for its next prompt.

**A running agy stays with its first conversation.** After `/clear`, or `/resume` or `/fork` inside agy, the pane gets no mail, and a sender's wake-up can start a turn in the hidden earlier conversation. Restart agy to chat from a new conversation. An Esc in agy leaves its busy mark set, so mail waits for its next prompt or for `mailbox-chat.py deliver --pane <pane>`.

**Another program that consumes a Claude pane's mail competes with the hook.** One that removes messages with `msg read --ack` or `msg ack` can take a message before the hook sees it.

**Codex can take mail only after its first prompt.** Codex registers a conversation on its first prompt, not at launch, which is why the launch line in *Setup* includes the READY prompt. A Codex started without one reports `receiver: none`, and its mail waits until you prompt it. After `/clear`, mail still goes to the cleared conversation until you give the new one a prompt, so give it one before the chat continues.

**A Codex on the shared background server cannot chat.** Without `--no-daemon`, Codex can run its hooks and commands in a shared app-server that carries the ids of the pane that started it. The script refuses to act from that server: it registers no thread there and ignores a registration it made earlier, so that Codex reports `receiver: none` and its mail waits, and `say`, `status` and `deliver` run under it exit with an error naming `--no-daemon`. Restart that Codex with the launch line from *Setup*.

**Never put a topic on an agent's command line.** Duplicate as Companion starts each pane's program again with the same command line, so `claude "chat with codex about the retry bug"` in a pane makes the copy start that chat too, unasked. Ask in the pane instead. The Codex and agy launch lines in *Setup* are safe to copy: their READY prompts carry no topic.

**A failed hand-over to Codex may be incomplete.** agterm shows a banner for a hook that exits nonzero, and `agtermctl hooks list` keeps its last failure. The hand-over Codex's own start runs, the Claude waiter and the agy hook log to `codex-<pane>.log`, `claude-<pane>.log` and `agy-<pane>.log` in the script's state directory, `~/Library/Application Support/agterm-mailbox-chat`. Codex may already have accepted a message whose ack then failed, so read the Codex pane before retrying with `mailbox-chat.py deliver`, or the same message can arrive twice.

**The state directory must stay outside every sandbox's writable roots.** The hooks and allowlisted sends run outside the sandbox and act on what `~/Library/Application Support/agterm-mailbox-chat` holds. The default Codex and agy sandboxes cannot write there; agy's can write `~/Library/Caches`, which is why the state is not kept there. A Codex started from your home folder or given extra writable roots that cover the directory can, and could then plant a value those unsandboxed calls act on.

**Restart the agents after upgrading.** The script's state moved from the system temp directory to `~/Library/Application Support/agterm-mailbox-chat`, and an agent registered under the old version keeps using the old one until it restarts.

**If Codex is missing from agterm's `PATH`, update your hook after upgrading.** An earlier version ran the Codex executable it recorded at registration; the agterm message hook now runs the one its `hooks.conf` line names, or `codex` on agterm's `PATH`. If your Codex is not on that `PATH`, mail to it fails with a hook banner until you add `--codex` to the line as in *Setup* step 6 and run `agtermctl hooks reload`.

**A Copilot pane takes mail only after it started the chat.** Mail to a Copilot that has not sent reports `receiver: none` and waits in the mailbox.

**While Copilot waits for a reply, its pane shows "Working" and holds what you type.** A prompt you submit then runs only after the reply arrives or the 10 minutes pass. agterm's status hooks run beside the wait, so the sidebar shows that Copilot as completed while it waits. Press Ctrl+C to stop waiting; a reply that comes later, or after the 10 minutes, arrives at the end of Copilot's next turn, so it needs a prompt from you.

**An interrupted peer can hold Copilot until its wait ends.** An Esc in the Claude Code or agy pane leaves that agent marked busy, and the script cannot tell that from a turn still running, so it can leave Copilot waiting up to 10 minutes. Prompt that agent, or press Ctrl+C in Copilot.

**Mail already waiting for Copilot ends its next wait.** When a reply that came after Ctrl+C or after the 10 minutes, or other mail, is still in Copilot's mailbox when it sends again, that mail arrives first and ends the wait. If Copilot has already gone idle when the new reply arrives, prompt it to pick up the reply.

**A Copilot reply follows its conversation.** After `/clear` or `/resume`, the pane still reports `receiver: copilot`, but a reply to a send from the earlier conversation waits in the mailbox until the new one sends.

**Copilot runs at most 8 replies in a row.** Copilot ignores a ninth consecutive `block`, so after the eighth reply without a prompt from you the next one waits until you prompt Copilot.

**Unread mail is lost** when agterm quits, and when the receiving pane closes or its program is restarted: agterm keeps mailboxes in memory and drops one with its pane. A Claude Code turn interrupted with Esc reports no end, so its mail waits until the next turn completes.

The recipe never types into a pane, starts, restarts or stops an agent, or closes anything. Remote panes are not supported.
