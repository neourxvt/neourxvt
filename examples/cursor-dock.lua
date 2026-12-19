-- Docks the row being typed in at the bottom of the window while typing in
-- the scrollback.
--
-- With scrollTtyTyping disabled, typing no longer jumps back to the bottom
-- of the scrollback. This plugin shows the cursor's row in a box at the
-- bottom of the window, set apart by a background pattern, so you can see
-- what you type while you read and scroll through the history. Typing while
-- scrolled up enables the box until the view returns to the bottom;
-- meanwhile it is shown whenever the cursor's row is out of view, and
-- hidden while it is in view, e.g. after scrolling back down to it.
--
-- The box shows only the cursor's row, also when the input spans several
-- rows, as the terminal cannot tell which rows a program's input consists
-- of. The box is always a single row, so the scrollback above it does not
-- shift while typing.
--
-- Left-dragging in the box selects the text shown in it. Other selection
-- gestures (double/triple clicks, extending, rectangles) are not supported
-- in the box, and selections started above it are not stopped at its edge.
local api = nrxvt.api

local min, max = math.min, math.max

-- Options, set e.g. with nrxvt.opt.plugins.cursorDock.pattern = "hatch":
--   pattern  the background pattern of the box: "gradient", "hatch" or
--            "none"
--   color    the color index the pattern is drawn in, -1 for patternColor,
--            which defaults to the background faded towards the foreground
local cfg = api.plugin_opt { pattern = "gradient", color = -1 }

local decoration = false
if cfg.pattern ~= "none" then
  decoration = { pattern = cfg.pattern, color = cfg.color >= 0 and cfg.color or nil }
end

-- the terminal's own colors without attributes, instead of the default
-- black on yellow of overlays, and the pattern
local function plain (decoration)
  return { api.style {
    fg = "default", bg = "default", bold = false, italic = false,
    underline = false, reverse = false, blink = false,
    decoration = decoration,
  } }
end
local PLAIN = plain (decoration)
-- the same bits urxvt draws selections with, so highlightColor applies;
-- these cells are reversed and left without the pattern, which would
-- start from their foreground color
local UNDECORATED = plain (false)
local SELECTED = { UNDECORATED[1], UNDECORATED[2] + api.RS_Sel + api.RS_RVid }
local CURSOR = { UNDECORATED[1], UNDECORATED[2] + api.RS_RVid }

local function hide (d)
  d.drag = nil
  if d.shown then
    d.ov:hide ()
    d.shown = false
  end
end

-- Copies the cursor's row into the overlay, with the selection and a fake
-- cursor, as the real cursor is not drawn while the view is scrolled up.
local function render (t, d)
  local nrow, ncol = api.nrow (t), api.ncol (t)
  local row, ccol = api.cursor (t)

  -- the row itself is in view, the dock would only cover it
  local view = api.view_start (t)
  if row >= view and row <= view + nrow - 1 then
    hide (d)
    return
  end

  -- overlays have a fixed size, recreate it when the terminal width changes
  if not d.ov or d.ncol ~= ncol then
    if d.ov then d.ov:close () end
    d.ov = api.new_overlay (t, 0, -1, ncol, 1, false, unpack (PLAIN))
    d.ncol, d.sig, d.shown = ncol, nil, false
  end

  local br, bc = api.selection_beg (t)
  local er, ec = api.selection_end (t)

  -- the row's cells, padded to the full width so they also overwrite the
  -- previous contents
  local cells = api.cells (t, row)
  for c = #cells + 1, ncol do cells[c] = " " end
  local text = table.concat (cells)

  d.row = row

  -- this runs on every redraw, only rewrite the overlay if anything changed
  local sig = table.concat ({ row, ccol, br, bc, er, ec, text }, "\0")
  if sig ~= d.sig then
    d.sig = sig
    d.ov:set (0, 0, text, unpack (PLAIN))

    -- the selected columns [c0, c1) of the row, beg/end are 0 when there is
    -- no selection, which selects nothing
    if row >= br and row <= er then
      local c0 = row == br and bc or 0
      local c1 = row == er and min (ec, ncol) or ncol
      if c0 < c1 then
        -- start at the first column of a wide character
        if cells[c0 + 1] == "" and c0 > 0 then c0 = c0 - 1 end
        d.ov:set (c0, 0, table.concat (cells, "", c0 + 1, c1), unpack (SELECTED))
      end
    end

    local col = (cells[ccol + 1] == "" and ccol > 0) and ccol - 1 or ccol
    d.ov:set (col, 0, cells[col + 1], unpack (CURSOR))
  end

  if not d.shown then
    d.ov:show ()
    d.shown = true
  end
end

api.on_start (function (t)
  t.cursor_dock = {}
end)

-- Keys that scroll the view (Shift+Page Up, ...) also have a string, so
-- only keys that write to the program count as typing. The write happens
-- while the key press is handled, before the next redraw.
api.on_key_press (function (t, ev, keysym, str)
  local d = t.cursor_dock
  if d then d.key = true end
end)

api.on_tt_write (function (t, data)
  local d = t.cursor_dock
  if d and d.key then
    -- whether the key returns the view to the bottom is decided after
    -- this hook, so check that on the next redraw
    d.pending = true
    if api.view_start (t) < 0 then api.refresh (t) end
  end
end)

api.on_refresh_begin (function (t)
  local d = t.cursor_dock
  if not d then return end

  local view = api.view_start (t)
  d.key = false
  if d.pending then
    d.pending = false
    if view < 0 then d.active = true end
  end

  if d.active then render (t, d) end
end)

-- returning to the bottom ends typing in the scrollback
api.on_view_change (function (t, view)
  local d = t.cursor_dock
  if d and d.active and view == 0 then
    d.active = false
    hide (d)
  end
end)

-- mouse handling: left-drag selections of the docked row

-- the point in the docked row under a pointer event, pointers outside the
-- dock are clamped to its row
local function event_point (t, d, ev)
  return d.row, max (0, min (d.ncol - 1, ev.col))
end

-- whether a pointer event is in the dock, the last row of the window
local function in_dock (t, d, ev)
  return d and d.shown and ev.row - api.view_start (t) >= api.nrow (t) - 1
end

api.on_button_press (function (t, ev)
  local d = t.cursor_dock
  if not in_dock (t, d, ev) then return end

  if ev.button == 1 then
    local row, col = event_point (t, d, ev)
    d.drag = { row = row, col = col, moved = false }
    return true
  end

  -- extending would select the hidden rows below the dock, the wheel and
  -- pasting pass through
  return ev.button == 3
end)

api.on_motion_notify (function (t, ev)
  local d = t.cursor_dock
  local drag = d and d.drag
  if not drag then return end

  local row, col = event_point (t, d, ev)

  -- the end is exclusive and includes the character under the pointer
  local r0, c0, r1, c1 = drag.row, drag.col, row, col
  if r1 < r0 or (r1 == r0 and c1 < c0) then
    r0, c0, r1, c1 = r1, c1, r0, c0
  end
  api.selection_mark (t, drag.row, drag.col)
  api.selection_beg (t, r0, c0)
  api.selection_end (t, r1, c1 + 1)
  drag.moved = true
  return true
end)

api.on_button_release (function (t, ev)
  local d = t.cursor_dock
  if d and d.drag then
    -- a plain click selects nothing and keeps the previous selection text
    if d.drag.moved then api.selection_make (t, false, ev.time) end
    d.drag = nil
    return true
  end

  return in_dock (t, d, ev) and ev.button == 3
end)
