-- A reserved scrollbar anchored toward the nearest horizontal monitor edge.
local api = nrxvt.api

local THICKNESS = 3
local MIN_HANDLE = 20
local WHEEL_LINES = 3
local PRIORITY = 0
-- Holding Shift while clicking or dragging scrolls to the pointer's position
-- at this steady speed instead of jumping, slow enough to read along. The
-- glide only runs while both Shift and the button are held.
local GLIDE_LINES = 90     -- lines per second
local GLIDE_TICK = 1 / 60  -- seconds

local floor, min, max = math.floor, math.min, math.max

local function round(n) return floor(n + 0.5) end
local function clamp(n, low, high) return max(low, min(high, n)) end

local SHIFT_KEYSYMS = { [0xffe1] = true, [0xffe2] = true } -- Shift_L, Shift_R
-- Release events report layout-dependent keysyms for Shift keys (e.g.
-- ISO_Next_Group), so releases are matched by keycodes learned from presses.
local shift_keycodes = {}

local function stop_glide(s)
  if s.glide then
    s.glide = nil
    s.timer:stop()
  end
end

local function sync(t)
  local s = t.lua_scrollbar
  if not s then return end
  local _, _, _, length = s.bar:geometry()
  local history, rows = max(0, -api.top_row(t)), api.nrow(t)
  local shown = api.current_screen(t) == 0 and history > 0 and length > 0
  s.bar:visible(shown)
  if not shown then
    s.grab = nil
    stop_glide(s)
    return
  end

  local handle = min(length, max(MIN_HANDLE, round(length * rows / (rows + history))))
  local travel = length - handle
  local start = round(travel * (clamp(api.view_start(t), -history, 0) + history) / history)
  s.history, s.rows, s.length, s.handle, s.travel, s.start = history, rows, length, handle, travel, start
  -- Complete trees are cheap here: reuse three stable nodes and submit only
  -- when their final pixel geometry changes, even while history keeps growing.
  if start ~= s.last_start or handle ~= s.last_handle or length ~= s.last_length then
    s.tree.children[1].size.px = start
    s.tree.children[2].size.px = handle
    s.tree.children[3].size.px = length - start - handle
    s.bar:submit(s.tree)
    s.last_start, s.last_handle, s.last_length = start, handle, length
  end
end

-- One glide step toward the target row. Fractional lines carry over
-- between ticks, so the speed does not depend on the tick rate.
local function tick(t)
  local s = t.lua_scrollbar
  local g = s and s.glide
  if not g then return end
  g.carry = g.carry + GLIDE_LINES * GLIDE_TICK
  local lines = floor(g.carry)
  if lines == 0 then return end
  g.carry = g.carry - lines
  local view = api.view_start(t)
  local step = min(lines, math.abs(g.target - view))
  local now = api.view_start(t, view + (g.target < view and -step or step))
  -- Timers run outside of hooks, so the redraw must be scheduled explicitly;
  -- otherwise the glide only shows up with the next X event.
  api.refresh(t)
  -- Stop on arrival, or when the view cannot move any further.
  if now == g.target or now == view then stop_glide(s) end
end

-- Glides toward `row`, retargeting a glide already in progress.
local function glide(t, s, row)
  if row == api.view_start(t) then stop_glide(s); return end
  if s.glide then s.glide.target = row; return end
  s.glide = { target = row, carry = 0 }
  if s.timer then
    s.timer:start(GLIDE_TICK, GLIDE_TICK)
  else
    s.timer = api.timer(GLIDE_TICK, function () tick(t) end, GLIDE_TICK)
  end
end

-- Scrolls so the handle starts `grab` pixels above track position `y`,
-- mapping the handle's travel linearly onto the scrollback. With `slow`,
-- the view glides there; otherwise it jumps and ends any glide.
local function drag(t, s, y, grab, slow)
  local position = clamp(y - grab, 0, s.travel)
  local row = -s.history + round(s.history * position / s.travel)
  if slow then
    glide(t, s, row)
  else
    stop_glide(s)
    if row ~= api.view_start(t) then api.view_start(t, row) end
  end
end

local function input(t, bar, ev)
  local s = t.lua_scrollbar
  if ev.type == "cancel" then s.grab = nil; stop_glide(s); return end
  if ev.type == "resize" then sync(t); return end
  -- Use current history and track geometry if output/resize arrived before
  -- the next scheduled frame; dragging never uses a stale scroll range.
  sync(t)
  if not bar:visible() then return end
  if ev.type == "button_press" then
    if ev.button == 4 or ev.button == 5 then
      stop_glide(s)
      api.view_start(t, api.view_start(t) + (ev.button == 4 and -WHEEL_LINES or WHEEL_LINES))
    elseif ev.button == 1 and s.travel > 0 then
      -- Pressing the handle keeps the pointer's offset within it. Pressing
      -- the track warps the handle's center to the pointer first; in both
      -- cases the drag continues while the button is held.
      local inside = ev.y >= s.start and ev.y < s.start + s.handle
      local grab = inside and ev.y - s.start or floor(s.handle / 2)
      if inside then stop_glide(s) else drag(t, s, ev.y, grab, ev.shift) end
      if bar:capture(ev) then s.grab = grab end
    elseif ev.button == 3 then
      -- Right click anywhere on the track jumps back to the live bottom.
      s.grab = nil
      stop_glide(s)
      bar:release()
      api.view_start(t, 0)
    end
  elseif ev.type == "motion" and s.grab then
    -- Motion carries the modifier state, covering Shift releases that the
    -- key hooks missed, e.g. while another window had the keyboard focus.
    -- Without Shift, the drag jumps to the pointer again.
    if not ev.shift then s.shift_down = {} end
    if s.travel > 0 then
      s.grab = min(s.grab, s.handle - 1)
      drag(t, s, ev.y, s.grab, ev.shift)
    end
  elseif ev.type == "button_release" and ev.button == 1 then
    s.grab = nil
    stop_glide(s)
    bar:release()
  end
end

local function new_bar(t, edge)
  return api.new_bar(t, { edge = edge, thickness = THICKNESS, priority = PRIORITY,
                     visible = false, on_event = input })
end

local function anchor(t)
  local s = t.lua_scrollbar
  if not s then return end
  local x, _, width, _, monitor_x, _, monitor_width = api.window_geometry(t)
  if not x then return end
  -- Compare decorated frame centers, so i3 borders and monitor offsets do
  -- not bias placement. Centered and full-width windows keep the left bar.
  local edge = 2 * x + width > 2 * monitor_x + monitor_width and "right" or "left"
  if edge == s.edge then return end
  -- Edge reservations are immutable. Replace the bar before the deferred
  -- geometry pass, keeping the total reserved width and text grid unchanged.
  s.bar:close()
  s.edge, s.bar = edge, new_bar(t, edge)
  s.last_start, s.last_handle, s.last_length = nil, nil, nil
  sync(t)
end

api.on_init (function (t)
  local s = {
    edge = "left",
    shift_down = {}, -- keycodes of Shift keys seen pressed
    tree = { bg = "background", children = {
      { id = "before", size = { px = 0 } },
      { id = "handle", size = { px = 0 }, bg = 8 },
      { id = "after", size = { px = 0 } },
    } },
  }
  t.lua_scrollbar = s
  s.bar = new_bar(t, s.edge)
end)

-- Placement queries run on window events, never on the output refresh path.
-- Property changes include i3 updating its frame extents after border changes.
api.on_start (anchor)
api.on_configure_notify (anchor)
api.on_map_notify (anchor)
api.on_property_notify (function (t, ev)
  if ev.window == api.window(t) then anchor(t) end
end)

-- One tuple/geometry calculation per refresh covers resets and explicit
-- scrollback clearing as well as ordinary output, without a polling timer.
api.on_start (sync)
api.on_refresh_begin (sync)
api.on_screen_change (sync)
api.on_reset (sync)

-- Shift releases stop a glide where it is, without waiting for pointer
-- motion.
-- Keys are never consumed, so the program still receives them.
api.on_key_press (function (t, ev, keysym)
  local s = t.lua_scrollbar
  if not s or not SHIFT_KEYSYMS[keysym] then return end
  shift_keycodes[ev.keycode] = true
  s.shift_down[ev.keycode] = true
end)
api.on_key_release (function (t, ev)
  local s = t.lua_scrollbar
  if not s or not shift_keycodes[ev.keycode] then return end
  s.shift_down[ev.keycode] = nil
  -- With both Shift keys held, releasing one keeps gliding.
  if not next(s.shift_down) then stop_glide(s) end
end)

api.on_destroy (function (t)
  local s = t.lua_scrollbar
  if s then stop_glide(s) end
end)
