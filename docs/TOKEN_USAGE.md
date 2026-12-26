# Token usage

Yardlet counts the tokens Claude Code, Codex, Antigravity CLI, OpenCode and Grok Build record in their own files on this Mac and shows them
with each account's plan limits: on Home's Projects view over the projects, in Settings › Usage, and on one line under Usage in
the menu bar menu and the sidebar's account menu. Scheduled tasks says what each schedule's runs used. Nothing is sent
anywhere and no model is asked anything. The Windows app counts the same way and shows it in the same places,
with the notification area's menu for the menu bar's;
what differs there is in PLATFORM_PORTABILITY.md ("Token usage").

## Where it shows

- **Home:** a band over the projects in its Projects view. Its heading reads today's tokens and their API-equivalent cost ("Usage ·
  5.48B tokens today · $2,124 API equivalent") and opens Settings › Usage. Under it, the last 14 days as bars (today
  in the accent) and the three limit windows closest to running out, each with its account, harness mark, the share
  left and, when the window runs out before it resets at its recent pace, "runs out in 1 hr, 30 min". While the band
  shows, the line over the composer leaves out its nearly spent limits, which the band already says, and keeps the
  Mac's own warnings; on the desk (the Now view) the line names them. With Home shown, an account's limits are read again once its reading is 15 minutes old, the span
  the pace needs between two readings; a reading a menu, a list or a limit card made meanwhile is used instead of
  starting the account's CLI again (`AccountCheckPolicy.ifOlderThan`).
- **Settings › Usage** (after Harness Accounts), as the Claude and Codex apps put usage in Settings:
  - **Plan limits:** every account with a limit, each window on the bar grid every limit uses, with when it resets or,
    in orange, when it runs out first at this pace. This is where Settings shows the limits in full; Settings › Harness
    Accounts says each account's on one line.
  - **Token usage** for Today, 7 days or 30 days: tokens, API-equivalent cost, requests and the share of input read
    from the cache; the last 30 days as bars of their cost with the chosen range in the accent; the range's tokens and
    cost by kind (cache reads, new input, cache writes, output: two bars and a table); and where it went, by model,
    project, task or account, six rows and then "Show more". Its bars compare cost while any row has a price; a model
    without one ("No price") then shows its tokens and no bar.
  - The prices' source and date, and the switch.
- **Menus:** "5.48B tokens today · $2,124 API equivalent" first under Usage. In the sidebar's account menu it opens
  Settings › Usage.
- **Scheduled tasks:** a schedule's details say, under Usage, what the turns its runs started used in the last 7 days:
  "42.1M tokens in the last 7 days · $14.44 API equivalent" (see Schedules under How it counts). The line is not there
  while counting is off, nor in another Mac's window. Nor is it while nothing is counted for a schedule whose runs go to
  a harness whose files are not read (by the continued task's harness, for a schedule that continues one): its
  transcripts are not read, so "0 tokens" would not be true.

## Turning it on and off

- Settings › Usage › **Count token usage**, on by default. It is also in the settings the agents' settings tools
  list (`token_usage`).
- Turning it off stops reading and watching, and deletes `~/.yardlet/usage/` with every count in it. The transcripts
  stay as they are; they belong to their harnesses. The limits stay in Settings › Usage and the menus, as they
  come from the account checks Yardlet makes anyway. Turning it on reads the transcripts again.

## What is read

- Claude Code: `projects/**/*.jsonl` of the default config folder (`~/.claude`) and of every saved account folder that
  keeps its own (most link to the default one's, which is read once). Each `assistant` line's `message.usage`: input,
  cache writes (5-minute and 1-hour), cache reads and output, with the model, `speed` and `inference_geo`.
- Codex: `sessions/**/rollout-*.jsonl` of `~/.codex` and of saved account folders. Each `token_count` event's running
  totals, counted as the difference from the one before; the model from `turn_context`, the folder from the first
  `session_meta`.
- Antigravity CLI: `brain/<conversation>/.system_generated/logs/transcript.jsonl` of `~/.gemini/antigravity-cli`,
  where every account's conversations are kept. Each `PLANNER_RESPONSE` line's `input_tokens` (new input, without the
  cache), `cache_read_tokens` and `output_tokens`, with `created_at` and the model, whose thinking level
  (`gemini-4-neon-high`) is dropped. The log records no cache writes. `transcript_full.jsonl` beside it and the
  `chunks` under it repeat the same responses and are not read. The log names neither its conversation, which is its
  folder's name, nor its folder: a task's folder is the one Yardlet opened it in, and a conversation Yardlet did not
  start goes by the folder `agy` last continued it in (`cache/last_conversations.json`), else by none.
- OpenCode: `opencode.db` of `~/.local/share/opencode` and of saved account folders (`<folder>/data/opencode`), a
  SQLite file OpenCode writes in place, read from a private copy with its write-ahead log. Each assistant row of
  `session_message` once its `data.time.completed` is set: `data.tokens` (`input` without the cache, `cache.read`,
  `cache.write`, and `output` plus `reasoning`, which OpenCode keeps apart), `data.model.id`, and the folder of its
  session (`session_v2.directory`). Only rows updated since the last read are read, from a minute before it, as a
  row may commit a moment after a later one; the steps counted in that minute are kept with the read's place, so
  reading it again adds nothing however long after. A database and log whose size and time have not changed are not
  copied or opened. The older `message` table repeats some steps and is not read.
- Grok Build: `logs/unified.jsonl` of `~/.grok` and of saved account folders (`GROK_HOME`), the log every `grok`
  process writes. Each `shell.turn.inference_done` line's `ctx`: `prompt_tokens` less `cached_prompt_tokens` as new
  input, the cached ones as cache reads, and `completion_tokens` (reasoning included) as output, with its session
  (`sid`). The line names no model: it is the session's last `model changed`, else the process's current model from
  the model catalog's lines. Grok calls this file an internal log, so a change to it may stop the count.
- Not counted: Cursor Agent keeps no token counts on disk (only its stream-json output carries them); Kiro CLI records
  credits, not tokens; Muse Code, Kimi Code, Hermes Agent and Pi had no session with a model turn on the Mac this was
  checked on, so their files' counts are not verified and not read.
- Each file is read only past where it last stopped, from a file-system watch (FSEvents, two seconds' latency, so a
  streaming turn's writes come as one read). A line still being written waits for the next read. A file replaced or
  cut short is read again from its start. The first read takes every transcript modified within a year, once, at a low
  priority (about two minutes for 15 GB in a debug build).

## How it counts

- **Once per response.** Claude Code writes one line per content block of a response, each with the response's usage
  and an output that grows to its final count. Each `message.id` counts once, with its largest output; a later line
  adds only the output not counted yet. A forked or branched conversation copies earlier responses into a new file;
  those ids were counted, so the copy adds nothing. The ids of the last 14 days are kept for this.
- **Antigravity's and Grok's requests** count once by conversation, step and time, so a log written again from its
  start adds nothing.
- **Codex's replayed history.** A subagent's rollout first replays its parent's history up to
  `subagent_history_start_ordinal`; its counts are not counted, and a repeated total (a count that only refreshed
  the limits) adds nothing.
- **Days** are the Mac's calendar days at the time of each request. Counts older than a year are dropped.
- **Accounts:** a session Yardlet runs counts against the account its task is on when the request is read (a task
  moved to another account counts there from then on); any other session against its harness's default login. The
  names are the Usage lines' (the address, with a team's organization). History read when counting is first turned on
  counts against the account each task is on at that time.
- **Projects** are the sidebar's (a worktree counts with its project); a session Yardlet did not start goes to the
  project whose folder holds its folder, else to the folder's name.
- **Schedules:** a request in a turn a schedule's run started counts for that schedule as well, in the task the run
  started or continued, from the run's start to the end of that turn (`ScheduledTaskRun.endedAt`). The person's own
  turns in the same task count for none. A run's turn starts as its message goes, if the task is then working on it,
  so a turn that ends before the run is recorded is still the run's. A run whose message waits for a usage limit to
  reset or an account to move starts no turn. A request stamped up to two seconds after a run's turn ended still counts
  for it, as a CLI may stamp its last line a moment after it says the turn ended, but never one from the task's next
  turn, which may start sooner. A session's turns are asked about with its account, and again as soon as a run starts
  or ends a turn. History read when counting is turned on counts for a schedule only the turns of the runs
  it still keeps (its last 50) that ended: not a turn a quit cut off, nor a run from before Yardlet kept its end.

## Prices

The API-equivalent cost uses the providers' public prices, copied into Yardlet with the date of the copy
(`TokenUsagePrices`), never fetched:

- Anthropic, <https://platform.claude.com/docs/en/about-claude/pricing>, 2026-12-22: input, 5-minute and 1-hour cache
  writes, cache reads and output per model, including Claude Opus 5.6 and Claude Sonnet 5.6; Claude Haiku 5.5's prices
  over 100,000 prompt tokens; fast mode at twice the rates on the models that have it; US-only inference at 1.1 times.
- OpenAI, <https://developers.openai.com/api/docs/pricing>, 2026-12-22: the GPT-6 family, including GPT-6.3 Astra,
  GPT-6.2 Astra and GPT-6.2 Sol, at the Standard tier, with long-context prices over 272K input tokens; a cache write
  at the 30-minute write price. Codex's Fast and Ultrafast premiums are not included in this estimate.
- Google, <https://aistudio.google.com/docs/pricing>, `2026-12-22`: Gemini Helium and Gemini 4 Carbon, Neon, Hydrogen
  and Argon at the paid tier's Standard prices (input, cache reads and output, which includes thinking). A Claude model
  Antigravity runs is priced at Anthropic's table.

A model missing from the table is counted in tokens only and named "No price" by model. A subscription does not pay
these dollars, as the page says under the numbers; it pays in plan limits.

## Pace

When a limit window runs out is worked out from the limit's own readings, never from tokens: the share used in two
readings of the same window at least 15 minutes apart within the last hour, and the latest no older than 30 minutes.
It shows only when that comes before the window resets. The readings are the account checks the Usage lines already
make, kept in memory only.

## What is kept

`~/.yardlet/usage/usage.sqlite3`, one file: counts by day, harness, model, provider session, folder and account (tokens
of each kind, requests and their cost); the counts of schedules' turns by day and schedule; how far each transcript was
read; and the response ids of the last 14 days. About 13 MB for two months of heavy use. Nothing else is written, and
the folder goes when counting is turned off.

## Work on the main thread

The reading, counting, summing and change check run off the main thread, and any replaced or discarded summary is
released off the main thread too. The app gets a summary of the last 30 days after a read that counted something, and
publishes it only when it differs; only the Home band, the usage page and a schedule's details read it, so a new count
redraws them and nothing else (`TokenUsageLedgerTests`: 60,000 responses read once, then each new response one read of
its own bytes and one publication).

A window on another Mac carries every range grouped every way, and its Settings page is built again for any change of a
setting or the vault while it watches. The Mac keeps those rows until the counts, the projects or what a row shows of a
task change, so a task's status changing all through a turn reads nothing again (`RemoteBridgeTests`). When the rows are
read, they share one list of tasks and look at each folder once, however many sessions ran there. That window also shows the host's
usage outside its Settings sheet, as this Mac's window shows its own: the Home band, the account menu's Usage lines and
⌘K's Usage and Harness Accounts. It follows the host's Settings and accounts while it is open, reading the Settings
again at most every 30 seconds after the host says they changed, never on a timer.
