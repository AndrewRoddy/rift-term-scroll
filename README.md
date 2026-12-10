# rift-term-scroll

Move through a terminal's output like a buffer, the way Neovim does.

Press `<A-a>` in the terminal (or in terminal-normal mode). Its whole history
(up to rift's 10,000 lines) opens as a buffer in the same window, where every motion, search, Visual mode
and yank works. Press `i` to go back to the live terminal and keep typing.

Nothing on screen moves when you press it: the copy opens with the same lines
on the same rows, in the same colors, with the cursor where the shell's cursor
was, and it's drawn in one frame. `i` back to the terminal is the same.

The buffer is a copy that's kept up to date: every 100 ms, new output is
added to it. With the cursor on the shell's cursor it follows the output, and
the copy moves the way the terminal would; anywhere else the cursor stays put.

rift keeps a buffer's cursor in the middle of the window (except near the
end), so a view that has the cursor elsewhere can't be kept. That only
happens opening from terminal-normal mode scrolled up, with the cursor off
the middle row: then the cursor goes to the middle row, and the text stays
where it is.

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
- The blank lines below the text aren't a place to be: `G`, or `j` past the
  text, lands on the last line of text.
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
  bottom_pad = 0,                   -- extra blank lines under the copy's text; they
                                    -- show at the bottom, so Alt+a moves the text up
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

Tested with rift 0.8.0 (`bash tests/same.sh`, `bash tests/buffer.sh`, `bash tests/live.sh`,
`bash tests/colors.sh`, `bash tests/pad.sh`,
`bash tests/multi.sh`).

`tests/same.sh` checks what's drawn: it runs the replay through
`tests/frames` (built with `cargo build --release` on first use), which
records every frame rift draws through a VT emulator, and requires every
frame after Alt+a or `i` to match the one before it.
