-- Docks the row being typed in at the bottom of the window while typing in
-- the scrollback.
--
-- With scrollTtyTyping disabled, typing no longer jumps back to the bottom
-- of the scrollback. This plugin shows the cursor's row in a box at the
-- bottom of the window, set apart by a background pattern, so you can see
-- what you type while you read through the history. The row keeps its
-- colors and attributes. Typing while scrolled up enables the box until the
-- view is scrolled again; meanwhile it is shown whenever the cursor's row is
-- out of view, and hidden while it is in view.
--
-- The box shows only the cursor's row, also when the input spans several
-- rows, as the terminal cannot tell which rows a program's input consists
-- of. The box is always a single row, so the scrollback above it does not
-- shift while typing.
--
-- Mouse events and selections in the box refer to the docked row (see
-- nrxvt.api.map_row): selections started in it stay in that row, also with
-- double/triple clicks, and selections started above it stop at its edge.
local api = nrxvt.api

local min = math.min
local band, bor, bxor = bit.band, bit.bor, bit.bxor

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

-- The cells keep their own renditions, with the pattern on top. Reversed
-- cells are left without it, as it would start from their foreground
-- color; that includes the selection and the fake cursor.
local DECORATED = { api.style { decoration = decoration } }
local UNDECORATED = { api.style { decoration = false } }
-- the fake cursor is drawn like urxvt's own block cursor without
-- cursorColor: reversed, in the terminal's default colors
local CURSOR = { api.style { fg = "default", bg = "default", decoration = false } }
-- the same bits urxvt draws selections with, so highlightColor applies
local RS_SEL = api.RS_Sel + api.RS_RVid
local RS_RVid = api.RS_RVid

-- (rend & and_mask) | or_mask for a pair of masks from api.style
local function apply (rend, masks)
  return bor (band (rend, masks[1]), masks[2])
end

-- ends the mapping of the window row the dock covers to the docked row
local function unmap (t, d)
  if d.win then
    api.map_row (t, d.win)
    d.win = nil
  end
end

local function hide (t, d)
  unmap (t, d)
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
    hide (t, d)
    return
  end

  -- overlays have a fixed size, recreate it when the terminal width changes
  if not d.ov or d.ncol ~= ncol then
    if d.ov then d.ov:close () end
    d.ov = api.new_overlay (t, 0, -1, ncol, 1, false)
    d.ncol, d.sig, d.shown = ncol, nil, false
  end

  local br, bc = api.selection_beg (t)
  local er, ec = api.selection_end (t)

  -- the row's cells, padded to the full width so they also overwrite the
  -- previous contents, and their renditions, which cover the full width
  local cells = api.cells (t, row)
  for c = #cells + 1, ncol do cells[c] = " " end
  local rends = api.rends (t, row)

  -- mouse events and selections in the dock refer to the docked row
  d.win = nrow - 1
  api.map_row (t, d.win, row)

  -- this runs on every redraw, only rewrite the overlay if anything changed
  local sig = table.concat ({ row, ccol, br, bc, er, ec,
                              table.concat (cells), table.concat (rends, ",") }, "\0")
  if sig ~= d.sig then
    d.sig = sig

    -- the selected columns [s0, s1) of the row, beg/end are 0 when there is
    -- no selection, which selects nothing
    local s0, s1 = 0, 0
    if row >= br and row <= er then
      s0 = row == br and bc or 0
      s1 = row == er and min (ec, ncol) or ncol
    end

    -- the rendition each cell is shown with, wide characters take the one
    -- of their first column, so a selection or the cursor covers them as a
    -- whole
    local shown = {}
    for c = 1, ncol do
      local col = (cells[c] == "" and c > 1) and c - 1 or c
      local r = rends[col]
      if col - 1 == ccol or (cells[ccol + 1] == "" and col == ccol) then
        r = bxor (apply (r, CURSOR), RS_RVid)
      elseif col - 1 >= s0 and col - 1 < s1 then
        r = bxor (apply (r, UNDECORATED), RS_SEL)
      elseif band (r, RS_RVid) ~= 0 then
        r = apply (r, UNDECORATED)
      else
        r = apply (r, DECORATED)
      end
      shown[c] = r
    end

    -- write runs of cells with the same rendition, the and_mask 0 replaces
    -- the overlay's default rendition completely
    local c0 = 1
    for c = 2, ncol + 1 do
      if c > ncol or shown[c] ~= shown[c0] then
        d.ov:set (c0 - 1, 0, table.concat (cells, "", c0, c - 1), 0, shown[c0])
        c0 = c
      end
    end
  end

  if not d.shown then
    d.ov:show ()
    d.shown = true
  end
end

api.on_start (function (t)
  t.cursor_dock = { view = api.view_start (t) }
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
  d.undo = nil
  -- the view also changes without on_view_change, e.g. when output returns
  -- it to the bottom with scrollTtyOutput, which ends the dock as well
  d.view = view
  if view == 0 then d.active = false end
  if d.pending then
    d.pending = false
    if view < 0 then d.active = true end
  end

  if d.active then
    render (t, d)
  else
    hide (t, d)
  end
end)

-- Scrolling the view ends the dock, until typing enables it again. With
-- scrollWithBuffer, output moving lines into the scrollback also moves the
-- view along with them, which is not scrolling: that happens right before
-- on_scroll_back, which then undoes the change made here.
api.on_view_change (function (t, view)
  local d = t.cursor_dock
  if not d then return end

  d.undo = { delta = view - d.view, active = d.active, pending = d.pending }
  d.view = view
  d.active, d.pending = false, false
  -- the dock is hidden on the next redraw, the row under it shows again
  -- right away, e.g. while auto-scrolling a selection
  unmap (t, d)
end)

api.on_scroll_back (function (t, lines)
  local d = t.cursor_dock
  local undo = d and d.undo
  if not undo then return end

  d.undo = nil
  -- the view followed the lines, it moves by less at the top of the
  -- scrollback
  if undo.delta < 0 and undo.delta >= -lines then
    d.active, d.pending = undo.active, undo.pending
  end
end)
