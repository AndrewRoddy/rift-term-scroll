-- rift-term-scroll: move through a terminal's output like a buffer, the way
-- Neovim's terminal-normal mode does.
--
-- Alt+a (`buffer_key`), in terminal or terminal-normal mode, copies the
-- terminal's whole history into a scratch buffer and shows that in the terminal's window, updating it as
-- the shell prints more. Every motion, search, Visual mode and yank works
-- there because it's an ordinary buffer. `i` (or anything else that enters
-- Insert mode) goes back to the live terminal and deletes the copy.
--
-- Leaving terminal mode with rift's own <C-\> doesn't make a copy. For that,
-- the usual Vim scroll keys are put on rift's terminal scrolling in
-- terminal-normal mode ("tn"), and `k` / `j` scroll at the screen's edges.
local M = {
  name = "rift-term-scroll",
  version = "0.4.0",
  api_level = 1,
  options = {
    edge_scroll = { type = "boolean", default = true, desc = "`k` on the top row and `j` on the bottom row scroll the history" },
    buffer_key = { type = "string", default = "<A-a>", desc = "Opens the history as a buffer, from terminal or terminal-normal mode (\"\" for none)" },
    update_ms = { type = "integer", default = 100, desc = "How often the open copy is brought up to date, in ms" },
    jump = { type = "boolean", default = true, desc = "`gg` / `G` scroll to the top / bottom of the history" },
    bottom_pad = { type = "integer", default = 0, desc = "Extra blank lines below the copy's text; at the bottom they're on screen, so the text sits that far up (and Alt+a moves it)" },
    colors = { type = "boolean", default = true, desc = "The copy keeps the terminal's colors and bold / italic / underline" },
    keys = {
      type = "table",
      merge = "shallow",
      default = {
        ["<C-y>"] = "terminal:scroll:1",
        ["<C-e>"] = "terminal:scroll:-1",
        ["<C-b>"] = "terminal:scroll_page_up",
        ["<C-f>"] = "terminal:scroll_page_down",
        ["<PageUp>"] = "terminal:scroll_page_up",
        ["<PageDown>"] = "terminal:scroll_page_down",
      },
      desc = "More terminal-normal maps, key -> action (false drops a key)",
    },
  },
}

local function term_here()
  return rift.term.of(rift.buf())
end

local function scroll(lines)
  rift.action.run("terminal:scroll", { lines })
end

---------------------------------------------------------------------------
-- Scrolling the live terminal
---------------------------------------------------------------------------

local edge_scroll = true

-- `k` on the top row / `j` on the bottom row scroll one line instead.
local function edge_move(dir)
  local move = dir < 0 and "editor:move:up" or "editor:move:down"
  if not edge_scroll or not term_here() then
    rift.action.run(move)
    return
  end
  local row = rift.win():cursor().row
  local last = rift.buf():info().line_count
  if dir < 0 and row <= 1 then
    scroll(1)
  elseif dir > 0 and row >= last then
    scroll(-1)
  else
    rift.action.run(move)
  end
end

function M.up() edge_move(-1) end
function M.down() edge_move(1) end

local function jump(dir)
  local term = term_here()
  if not term then return end
  local info = term:info()
  -- More than the whole history: the terminal stops at its end.
  scroll(dir * (info.history + info.rows))
  rift.win():set_cursor({ row = dir > 0 and 1 or rift.buf():info().line_count, col = 0 })
end

function M.top() jump(1) end
function M.bottom() jump(-1) end

---------------------------------------------------------------------------
-- The history as a buffer
---------------------------------------------------------------------------

-- The open copies, by the copy's buffer id: one per window that has one.
-- buf, term: Buf handles. win: the window it opened in. lines: what's in it.
local views = {}
local update_ms = 100
local colors = true
local pad = 0
local NS = "rift-term-scroll"
local mode = "normal"  -- from ModeChanged, which tells operator-pending apart

-- Term:lines returns at most 5000 rows a call.
local CHUNK = 5000

-- How rift places a buffer in a window: it keeps the cursor in the middle,
-- except near the end, where the last line stays on the bottom row. A
-- plugin's set_scroll is undone on the next frame. So the copy shows what
-- the terminal showed only through the cursor's line and the copy's length.
local function view_top(cursor_row, n, rows)
  -- 0-based count of lines above the window's first row.
  return math.max(0, math.min(cursor_row - 1 - (rows // 2), n - rows))
end

-- The terminal's whole text: history, then the screen, one line per row,
-- blank rows below the prompt included, then `pad` blank lines. Blank rows at
-- the very top of the history (the shell's start-up leaves one) are left out,
-- at most `drop` of them; the copy's row i is the terminal's row i + dropped.
-- Trailing spaces go, except on the shell's cursor row, which keeps the
-- cells up to and under the cursor (so Normal mode's cursor can sit where
-- the shell's was). `spans[i]` is line i's colored runs (TermSpan), or nil.
-- Returns lines, info, spans, text (the last line that isn't blank, at least
-- the cursor's), dropped.
local function read_all(term, drop)
  local info = term:info()
  local lines, spans = {}, {}
  local first = 1
  local crow, ccol = info.cursor.row, info.cursor.col
  local dropped, leading = 0, true
  while first <= info.lines do
    local last = math.min(first + CHUNK - 1, info.lines)
    for i, l in ipairs(term:lines(first, last, { limit = CHUNK })) do
      local row = first + i - 1
      local text = l.text:gsub("%s+$", "")
      if row == crow and #text <= ccol then
        text = l.text:sub(1, ccol + 1)
        text = text .. string.rep(" ", ccol + 1 - #text)
      end
      if leading and text == "" and dropped < (drop or 0) and row ~= crow then
        dropped = dropped + 1
      else
        leading = false
        local n = #lines + 1
        lines[n] = text
        if colors and l.spans[1] then spans[n] = l.spans end
      end
    end
    first = last + 1
  end
  local text_n = #lines
  while text_n > math.max(crow - dropped, 1) and lines[text_n] == "" do text_n = text_n - 1 end
  for _ = 1, pad do lines[#lines + 1] = "" end
  if #lines == 0 then lines[1] = "" end
  return lines, info, spans, text_n, dropped
end

-- TermSpan -> decorate style. The terminal and rift name two flags apart.
local function style_of(sp)
  return {
    fg = sp.fg, bg = sp.bg,
    bold = sp.bold, italic = sp.italic, underline = sp.underline,
    reverse = sp.inverse, strike = sp.strikethrough,
  }
end

-- Colors rows `from`..`to` of the copy. Their text was just put there, so
-- nothing of ours is on them: rift drops a highlight whose text is replaced,
-- and moves the ones on lines that weren't touched.
local function paint(buf, lines, spans, from, to)
  if not colors then return end
  for row = from, to do
    local list = spans[row]
    if list then
      local len = #lines[row]
      for _, sp in ipairs(list) do
        -- Trimmed trailing spaces take the end of a run with them.
        local stop = math.min(sp.stop, len)
        if sp.start < stop then
          buf:decorate(NS, {
            start = { row = row, col = sp.start },
            stop = { row = row, col = stop },
          }, style_of(sp))
        end
      end
    end
  end
end

-- The shell's cursor, as a position in the copy.
local function shell_cursor(info, lines, dropped)
  local row = math.max(1, math.min(info.cursor.row - dropped, #lines))
  return { row = row, col = math.max(0, math.min(info.cursor.col, #lines[row] - 1)) }
end

-- Puts `lines` in the copy, changing only what's different. A cursor that
-- was on the shell's cursor follows it, so the copy moves the way the
-- terminal does; anywhere else it stays on its line.
local function show(view, win, lines, spans, info, text_n, dropped)
  local buf = view.buf
  local old = view.lines
  if buf:info().line_count ~= #old then old = buf:lines() end -- it was edited
  local first = 1
  while first <= #old and first <= #lines and old[first] == lines[first] do
    first = first + 1
  end
  local last_old, last_new = #old, #lines
  while last_old >= first and last_new >= first and old[last_old] == lines[last_new] do
    last_old, last_new = last_old - 1, last_new - 1
  end
  local cur = win:cursor()
  local follow = view.shell and cur.row == view.shell.row
  local shell = shell_cursor(info, lines, dropped)
  if last_old >= first or last_new >= first then
    -- Replace at least one line on each side, so it's never a pure insert
    -- or delete.
    if last_old < first or last_new < first then
      if first > 1 then
        first = first - 1
      else
        last_old, last_new = last_old + 1, last_new + 1
      end
    end
    buf:set_lines(first, last_old, table.move(lines, first, last_new, 1, {}))
    paint(buf, lines, spans, first, last_new)
    -- Replacing lines moves the cursor to the end of the new text, so it's
    -- always put back.
    if follow then
      win:set_cursor(shell)
    else
      local row = math.min(cur.row, #lines)
      win:set_cursor({ row = row, col = math.max(0, math.min(cur.col, #lines[row] - 1)) })
    end
  elseif follow and (shell.row ~= cur.row or shell.col ~= cur.col) then
    win:set_cursor(shell)
  end
  view.lines = lines
  view.text_n = text_n
  view.shell = shell
end

local function valid(h)
  return h and h:is_valid()
end

-- A window that shows `buf`, or nil.
local function shown_in(buf)
  for _, w in ipairs(rift.win.list()) do
    if w:buf().id == buf.id then return w end
  end
end

-- Each copy that's on screen. In the window you're in, only in Normal mode: a
-- selection, a search or an operator shouldn't have text change under it.
local function tick()
  for id, view in pairs(views) do
    if not valid(view.buf) then
      views[id] = nil
    elseif view.dirty then
      local win = view.win
      if not valid(win) or win:buf().id ~= id then win = shown_in(view.buf) end
      local term = rift.term.of(view.term)
      if win and term and (win.id ~= rift.win().id or mode == "normal") then
        view.win = win
        view.dirty = false
        local lines, info, spans, text_n, dropped = read_all(term, view.drop)
        show(view, win, lines, spans, info, text_n, dropped)
      end
    end
  end
end

-- Where the screen's top row is in `lines`: the number of rows above the
-- place where the rows now on screen appear, newest first. When the terminal
-- isn't scrolled up, that's its history. The bottom if they can't be found.
local function screen_top(lines, screen, info)
  local bottom = math.max(info.lines - info.rows, 0)
  for top = math.min(bottom, #lines - 1), 0, -1 do
    local same = true
    for i = 1, #screen do
      if ((lines[top + i] or ""):gsub("%s+$", "")) ~= screen[i] then
        same = false
        break
      end
    end
    if same then return top end
  end
  return bottom
end

-- Alt+a in terminal or terminal-normal mode.
function M.open()
  local term_buf = rift.buf()
  local term = rift.term.of(term_buf)
  if not term then return end
  local win = rift.win()
  local live = rift.mode.get() ~= "normal" -- terminal mode, typing into the shell
  local cur = win:cursor()
  -- What's on screen now, scrolled up or not.
  local screen = term_buf:lines()
  for i, l in ipairs(screen) do screen[i] = (l:gsub("%s+$", "")) end
  local all, info = read_all(term, 0)
  local top = screen_top(all, screen, info)
  -- Blank rows at the top of the history, above the screen, aren't needed.
  local lines, _, spans, text_n, dropped = read_all(term, top)
  top = top - dropped
  local rows = info.rows
  -- Where the cursor goes: where the shell's is, coming from terminal mode;
  -- the same place on screen, coming from terminal-normal mode. If rift
  -- would scroll the copy to show it there, the middle row instead: the
  -- text stays where it is, and only the cursor moves.
  local at
  if live then
    at = shell_cursor(info, lines, dropped)
  else
    local row = math.max(1, math.min(top + cur.row, #lines))
    at = { row = row, col = math.max(0, math.min(cur.col, #lines[row] - 1)) }
  end
  if view_top(at.row, #lines, rows) ~= top then
    local row = math.max(1, math.min(top + 1 + rows // 2, #lines))
    at = { row = row, col = math.max(0, math.min(at.col, #lines[row] - 1)) }
  end

  rift.action.run("terminal:exit")
  -- A copy this window had before, if you left it some other way than going
  -- back: unless another window shows it, it's no use now. Copies in other
  -- windows stay.
  for id, v in pairs(views) do
    if v.win.id == win.id and (not valid(v.buf) or not shown_in(v.buf)) then
      if valid(v.buf) then v.buf:close({ force = true }) end
      views[id] = nil
    end
  end
  local buf = rift.buf.create({ scratch = true, name = "terminal history", lines = lines })
  views[buf.id] = {
    buf = buf, term = term_buf, win = win, lines = lines, text_n = text_n,
    drop = dropped, shell = shell_cursor(info, lines, dropped), placed = at.row,
    dirty = false,
  }
  paint(buf, lines, spans, 1, #lines)
  -- i / a / I / A go straight back, without a frame of the copy in Insert mode.
  for _, k in ipairs({ "i", "a", "I", "A" }) do
    rift.map.set("n", k, M.back, { buf = buf, desc = "Go back to the live terminal" })
  end
  -- Line numbers would push full-width lines past the edge of the window.
  win:set_opt("number", false)
  -- buf:show is queued, and until it's applied set_cursor is checked against
  -- the terminal's lines. BufEnter comes once it's applied, before the frame
  -- is drawn, so the copy's first frame already has its cursor in place.
  local placed = false
  rift.event.once("BufEnter", function()
    if valid(win) and valid(buf) and win:buf().id == buf.id then
      placed = pcall(win.set_cursor, win, at)
    end
  end, { buf = buf })
  buf:show(win)
  -- In case BufEnter couldn't: a frame late, but in place.
  rift.schedule(function()
    if not placed and valid(win) and valid(buf) and win:buf().id == buf.id then
      win:set_cursor(at)
    end
  end)
end

-- Back to the live terminal, ready to type.
function M.back()
  local v = views[rift.buf().id]
  if not v then return end
  views[v.buf.id] = nil
  if rift.mode.get() ~= "normal" then rift.action.run("mode:normal") end
  if not valid(v.term) then
    rift.notify("That terminal has closed", "info")
    return
  end
  v.term:show()
  v.buf:close({ force = true })
  rift.action.run("mode:insert")
end

local function setup_buffer(key)
  rift.map.set("t", key, M.open, { desc = "Open the terminal's history as a buffer" })
  rift.map.set("tn", key, M.open, { desc = "Open the terminal's history as a buffer" })
  rift.cmd.register("TermScrollOpen", M.open, { desc = "Open the terminal's history as a buffer" })
  rift.cmd.register("TermScrollBack", M.back, { desc = "Go back to the live terminal" })
  -- However Insert mode is entered (i, a, o, c...), it goes back.
  rift.event.on("ModeChanged", function(ev)
    mode = ev.to
    if ev.to == "insert" and views[rift.buf().id] then
      rift.schedule(M.back)
    end
  end)
  -- The blank lines under the text aren't a place to be: G, or j past the
  -- text, lands on the last line of text. Visual mode and operators (VG, dG)
  -- can still reach them. (Not where Alt+a put the cursor itself.)
  rift.event.on("CursorMoved", function(ev)
    local view = views[ev.buf.id]
    if not view or mode ~= "normal" or rift.buf().id ~= ev.buf.id then return end
    if ev.row > view.text_n and ev.row ~= view.placed then
      rift.win():set_cursor({ row = math.max(view.text_n, 1), col = 0 })
    end
  end)
  rift.event.on("TermOutput", function(ev)
    for _, view in pairs(views) do
      if ev.buf.id == view.term.id then view.dirty = true end
    end
  end)
  rift.timer.start(update_ms, tick, { ["repeat"] = true })
end

function M.setup(opts)
  edge_scroll = opts.edge_scroll
  update_ms = opts.update_ms
  colors = opts.colors
  pad = math.max(opts.bottom_pad, 0)

  for k, action in pairs(opts.keys) do
    if action then rift.map.set("tn", k, action) end
  end

  if opts.jump then
    rift.cmd.register("TermScrollTop", M.top, { desc = "Scroll to the top of the terminal history" })
    rift.cmd.register("TermScrollBottom", M.bottom, { desc = "Scroll to the bottom of the terminal" })
    rift.map.set("tn", "gg", M.top, { desc = "Scroll to the top of the terminal history" })
    rift.map.set("tn", "G", M.bottom, { desc = "Scroll to the bottom of the terminal" })
  end

  if opts.edge_scroll then
    for _, k in ipairs({ "k", "<Up>" }) do
      rift.map.set("tn", k, M.up, { desc = "Move up; scroll the history on the top row" })
    end
    for _, k in ipairs({ "j", "<Down>" }) do
      rift.map.set("tn", k, M.down, { desc = "Move down; scroll the history on the bottom row" })
    end
  end

  if opts.buffer_key ~= "" then setup_buffer(opts.buffer_key) end
end

return M
