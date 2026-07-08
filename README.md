# coop.nvim

Pair program with Claude Code inside one nvim window. Claude's edits type out
at human speed in your buffer with a popup showing where it's working; you
keep editing at the same time. No file desync — Claude never touches the disk,
every edit goes through the buffer.

```
┌────────────────────────── nvim ──────────────────────────┐
│  ┌──────────────────────────┐   ┌──────────────────────┐ │
│  │ your buffer              │   │ :terminal            │ │
│  │                          │   │ claude code          │ │
│  │  ╭──────────────────────╮│   │                      │ │
│  │  │✎ claude · adding x ⠸ ││   │  $ coop wait         │ │
│  │  ╰──────────────────────╯│   │  $ coop insert ...   │ │
│  │ ✎ func retry(n)█         │   │                      │ │
│  └────────▲─────────────────┘   └──────────┬───────────┘ │
│           │ buffer api                     │ bin/coop    │
│  ┌────────┴────────────┐                   │             │
│  │ coop.nvim           │◀── --remote-expr ─┘             │
│  │  typing engine      │                                 │
│  │  @claude comments   │──▶ events.jsonl ──▶ coop wait   │
│  │  change events      │                                 │
│  └─────────────────────┘                                 │
└──────────────────────────────────────────────────────────┘
```

## why not MCP

nvim already ships an RPC server, and every `:terminal` child gets `$NVIM`
(the socket path) in its env. The `coop` CLI talks straight to the plugin over
`nvim --server $NVIM --remote-expr` — zero config, no extra server process.
Events flow the other way through a session `events.jsonl` that `coop wait`
blocks on, so Claude reacts to your edits and comments instead of polling
buffer contents.

## the desync fix

nvim chokes when the file changes on disk while the buffer has unsaved edits.
So Claude is banned from the disk: all of its edits are applied to the
*buffer* by the typing engine, anchored with extmarks so they stay correct
while you edit other parts of the file. Saving stays yours (`:w`), or Claude
runs `coop save` before executing code. Disk-side changes (git checkout, etc.)
are watched with `checktime` + a `FileChangedShell` guard: clean buffers
auto-reload, dirty buffers are kept and a conflict event tells Claude to
re-sync instead of clobbering.

## install

Requires nvim 0.10+.

lazy.nvim:

```lua
{
  'coop.nvim',
  dir = '/path/to/coop.nvim',
  config = function()
    require('coop').setup({})
  end,
}
```

## use

1. Open the file you want to work on.
2. `:CoopClaude` — opens Claude Code in a right split, already briefed and
   connected (`:CoopClaude!` for no auto-prompt, `:CoopClaude <args>` to pass
   args to the CLI).
3. Code. Claude codes too. Its edits type out with a `✎ claude · <what it's
   doing>` popup at the work site.
4. Want something changed? Leave a comment anywhere:

   ```lua
   -- @claude this leaks the file handle, fix it
   ```

   Claude sees it within a second, does the work, and deletes the comment.

If you type in insert mode near where Claude is typing, it pauses. If you edit
the exact region it's writing, its op cancels and it re-reads.

Commands: `:CoopStart` `:CoopStop` `:CoopStatus` `:CoopAttach` `:CoopClaude`
`:CoopConfig cps=60` (live tuning — same keys as `coop config`, plus
`autosave=false`, `popup=false`)

Claude-side CLI: `coop help` — and `PROTOCOL.md` / `coop brief` is the
contract the agent follows.

## config

```lua
require('coop').setup({
  typing = {
    cps = 45,                -- typing speed, chars/sec
    jitter = 0.4,            -- per-char randomness
    newline_pause_ms = 105,  -- breath at end of line
    highlight_ms = 450,      -- red flash before a replace/delete
  },
  autosave = {
    enabled = true,          -- flush buffer to disk after edits settle
    debounce_ms = 1500,      -- (also saves on FocusLost/BufLeave)
  },
  popup = { enabled = true, show_done_ms = 1200 },
  comment_tag = '@claude',
  auto_attach = true,        -- follow whatever file you edit
  debounce_ms = 700,         -- quiet time before your edits become an event
})
```

Highlights: `CoopPopup` `CoopPopupBorder` `CoopSign` `CoopTyped` `CoopReplacing`.

## using from outside :terminal (tmux etc.)

```sh
export COOP_NVIM=$(nvim --headless +'echo v:servername | q' ...)  # or :echo v:servername
coop status
```

## tests

```sh
bash tests/smoke.sh
```

Drives a real headless nvim through insert/replace/delete/comment/resolve/
conflict/save via the CLI.

## limitations (v1)

- One op types at a time (queued sequentially — like a person with one cursor).
- Comment directives are single-line.
- Undoing Claude mid-op cancels the op; the partial text stays until Claude
  cleans it up.
