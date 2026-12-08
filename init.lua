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
  version = "0.3.0",
  api_level = 1,
  options = {
    edge_scroll = { type = "boolean", default = true, desc = "`k` on the top row and `j` on the bottom row scroll the history" },
    buffer_key = { type = "string", default = "<A-a>", desc = "Opens the history as a buffer, from terminal or terminal-normal mode (\"\" for none)" },
    update_ms = { type = "integer", default = 100, desc = "How often the open copy is brought up to date, in ms" },
    jump = { type = "boolean", default = true, desc = "`gg` / `G` scroll to the top / bottom of the history" },
    bottom_pad = { type = "integer", default = 6, desc = "Blank lines below the copy's text; at the bottom they stay on screen, so the text sits that far up" },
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
local pad = 6
local NS = "rift-term-scroll"
local mode = "normal"  -- from ModeChanged, which tells operator-pending apart

-- Term:lines returns at most 5000 rows a call.
local CHUNK = 5000

-- The terminal's whole text: history, then the screen. Trailing spaces go,
-- and so do the blank rows below the shell's cursor. `spans[i]` is line i's
-- colored runs (TermSpan), or nil.
local function read_all(term)
  local info = term:info()
  local lines, spans = {}, {}
  local first = 1
  while first <= info.lines do
    local last = math.min(first + CHUNK - 1, info.lines)
    for _, l in ipairs(term:lines(first, last, { limit = CHUNK })) do
      local n = #lines + 1
      lines[n] = (l.text:gsub("%s+$", ""))
      if colors and l.spans[1] then spans[n] = l.spans end
    end
    first = last + 1
  end
  local keep = math.max(info.cursor.row, 1)
  while #lines > keep and lines[#lines] == "" do lines[#lines] = nil end
  for _ = 1, pad do lines[#lines + 1] = "" end
  return lines, info, spans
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

-- The bottom of the copy in `win`: the cursor on the last line of text, and
-- the `pad` blank lines under it on screen.
local function to_bottom(win, n)
  local last = math.max(n - pad, 1)
  win:set_cursor({ row = last, col = 0 })
  local height = win:info().height
  -- set_scroll's top is a 1-based row. A window shorter than the padding
  -- still shows the cursor.
  win:set_scroll(math.max(1, math.min(n - height + 1, last)), 0)
end

-- Puts `lines` in the copy, changing only what's different, and keeps the
-- cursor in `win` where it was (or follows the end, if it was on the last line).
local function show(view, win, lines, spans)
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
    local cur = win:cursor()
    local follow = cur.row >= #old - pad
    local top, left = win:scroll()
    buf:set_lines(first, last_old, table.move(lines, first, last_new, 1, {}))
    paint(buf, lines, spans, first, last_new)
    -- Replacing lines moves the cursor to the end of the new text.
    if follow then
      to_bottom(win, #lines)
    else
      local row = math.min(cur.row, #lines)
      win:set_cursor({ row = row, col = math.min(cur.col, #lines[row]) })
      win:set_scroll(top, left)
    end
  end
  view.lines = lines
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
        local lines, _, spans = read_all(term)
        show(view, win, lines, spans)
      end
    end
  end
end

-- Where the screen's top row is in `lines`: the place where the rows now
-- on screen appear, newest first. The bottom if they can't be found.
local function screen_top(lines, screen, info)
  local bottom = math.max(info.lines - info.rows, 0)
  for top = math.min(bottom, #lines - 1), 0, -1 do
    local same = true
    for i = 1, #screen do
      if (lines[top + i] or "") ~= screen[i] then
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
  local cur = win:cursor()
  -- What's on screen now, scrolled up or not.
  local screen = term_buf:lines()
  for i, l in ipairs(screen) do screen[i] = (l:gsub("%s+$", "")) end
  local lines, info, spans = read_all(term)
  local top = screen_top(lines, screen, info)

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
  views[buf.id] = { buf = buf, term = term_buf, win = win, lines = lines, dirty = false }
  paint(buf, lines, spans, 1, #lines)
  buf:show(win)
  -- Line numbers would push full-width lines past the edge of the window.
  win:set_opt("number", false)
  local row = math.max(1, math.min(top + cur.row, #lines))
  -- On the last line of text (where the shell's cursor is, coming from
  -- terminal mode): start at the bottom, as it'll be once output arrives.
  local bottom = row >= #lines - pad
  -- buf:show is queued: until it's applied the window still holds the
  -- terminal, and set_cursor would check the position against the terminal's
  -- lines ("position out of range" when that row is shorter there).
  rift.schedule(function()
    if not valid(win) or not valid(buf) or win:buf().id ~= buf.id then return end
    if bottom then return to_bottom(win, #lines) end
    win:set_cursor({ row = row, col = math.min(cur.col, #(lines[row] or "")) })
    win:set_scroll(top + 1, 0) -- `top` rows above; set_scroll is 1-based
  end)
end

-- Back to the live terminal, ready to type.
function M.back()
  local v = views[rift.buf().id]
  if not v then return end
  views[v.buf.id] = nil
  rift.action.run("mode:normal")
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
  -- The blank lines at the end aren't a place to be: G, or j past the text,
  -- lands on the last line of text, with the blank lines under it on screen.
  -- Visual mode and operators (VG, dG) can still reach them.
  rift.event.on("CursorMoved", function(ev)
    local view = views[ev.buf.id]
    if not view or mode ~= "normal" or pad == 0 or rift.buf().id ~= ev.buf.id then return end
    local lines = view.buf:info().line_count
    if ev.row > lines - pad and lines > pad then to_bottom(rift.win(), lines) end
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
