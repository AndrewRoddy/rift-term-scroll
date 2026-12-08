# rift-term-scroll

Move through a terminal's output like a buffer, the way Neovim does.

Press `<A-a>` in the terminal (or in terminal-normal mode). Its whole history
(up to rift's 10,000 lines) opens as a buffer in the same window, where every motion, search, Visual mode
and yank works. Press `i` to go back to the live terminal and keep typing.

The buffer is a copy that's kept up to date: every 100 ms, new output is
added to it. With the cursor on the last line of text it follows the output;
anywhere else the cursor stays put.

The copy ends in 6 blank lines (`bottom_pad`). At the bottom they stay on
screen, so the text sits 6 lines up from the window's edge, and output
arriving while you read doesn't shift the view as much. Opening from the live
terminal starts you there, and so does `G` (or `j` past the text): the cursor
stays on the last line of text, off the blank lines.

- Updates wait while you're in Visual mode, typing a command or search, or
  halfway through an operator, and for a second after Visual mode.
- A burst of output (more than 3 pages between updates) flashes the terminal's
  scrolling on screen, at most twice a second.
- It keeps the terminal's colors, and bold, italic, underline, strikethrough
  and reversed text. Trailing spaces are trimmed, so a background color that
  runs past the end of the text stops where the text does.
- Edits to it do nothing to the terminal, and it's deleted when you go back.
- Each window gets its own copy, of its own terminal: opening one leaves the
  copies in other windows alone, and they keep updating.
- Anything that enters Insert mode (`i`, `a`, `o`, `c`) goes back.
- Full-screen programs (vim, htop) have no history, so you get their screen.

## Without the copy

Leaving terminal mode another way (rift's `<C-\>`) makes no copy.
In terminal-normal mode this plugin adds:

| Key | Does |
|---|---|
| `k` / `<Up>` | Move up; on the top row, scroll the history up 5 lines |
| `j` / `<Down>` | Move down; on the bottom row, scroll back down 5 lines |
| `<C-y>` / `<C-e>` | Scroll up / down 5 lines |
| `<C-b>` / `<C-f>` | Scroll up / down 20 lines |
| `<PageUp>` / `<PageDown>` | Scroll up / down 20 lines |
| `gg` / `G` | Scroll to the top of the history / back to the bottom |

rift's own `<C-u>` / `<C-d>` (10 lines) still work, in terminal mode too.
Press `i` and type anything to jump back to the bottom.

rift only has 5- and 20-line scroll steps and no "top of history" action,
so `gg` / `G` page 500 times (enough for rift's 10,000-line history). rift
doesn't capture the mouse wheel.

## Options

```lua
{ "AndrewRoddy/rift-term-scroll", opts = {
  edge_scroll = true,               -- k/j scroll at the top/bottom row
  buffer_key = "<A-a>",             -- opens the history; false to disable
  update_ms = 100,                  -- how often the copy is updated
  bottom_pad = 6,                   -- blank lines under the copy's text; 0 for none
  jump = true,                      -- gg / G; false to disable
  colors = true,                    -- copy the terminal's colors; false for plain text
  jump_steps = 500,                 -- 20-line pages gg / G scroll
  keys = {
    ["<C-b>"] = false,              -- drop a default map
    ["<A-k>"] = "terminal:scroll_up",
  },
} },
```

## Install

rift-term-scroll installs through riftpm. Install riftpm first from
[Monster0506/riftpm](https://github.com/Monster0506/riftpm) (see its README),
then add rift-term-scroll to your `plugins.lua` spec:

```lua
{ "AndrewRoddy/rift-term-scroll" },
```

Run `:PluginSync` to clone it.

Tested with rift 0.8.0 (`bash tests/buffer.sh`, `bash tests/live.sh`,
`bash tests/colors.sh`, `bash tests/pad.sh`,
`bash tests/multi.sh`).
