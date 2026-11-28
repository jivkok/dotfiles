-- Rex backend for bin/worktrees.sh (wt).
--
-- Run by worktrees-rex.sh as `rex do <this file> --args -`, with a JSON object
-- on stdin. rex.args.op selects the operation; results go to stdout as plain
-- lines (print), and failures exit non-zero via rex.stop() with a message on
-- stdout prefixed "error: ".
--
-- Workspace identity: one Rex session per repository (label computed by the
-- caller from the repo name plus a hash of its path, so two repos with the
-- same basename never share a session) and one window per task inside it,
-- labelled with the branch. Windows are always acted on by ID once found, so a
-- block or window elsewhere sharing the branch's label can't be hit by
-- mistake.
--
-- Ops (args beyond "op"):
--   find   {session, window}                -> prints the window ID, or nothing
--   list   {session}                        -> prints each window label
--   create {session, window, cwd, main_pct, focus, panes=[{title, command, size}]}
--                                           -> prints the new window ID
--   focus  {session, window}                -> makes the window active
--   show   {session, window, caller_block, client}
--                                           -> asks a Rex app to show the window:
--                                              shown | noclient | missing (no such
--                                              REX_CLIENT) | refused <why>
--   close  {session, window, self_block}    -> prints closed | absent | deferred
--
-- The pane layout comes entirely from the caller (a bin/wt-templates/ file):
-- panes[1] is the main (left, full-height) pane, the rest stack top to bottom
-- in the right column. Nothing here knows which programs run in which pane.

local SHELL_FLAVOR = "com.superlogical.terminal.shell"
local a = rex.args or {}

local function fail(msg)
  print("error: " .. msg)
  rex.stop(1)
end

local function call(method, params)
  local r, err = rex.call(method, params)
  if r == nil and err ~= nil then
    fail(method .. ": " .. tostring(err))
  end
  return r
end

-- Returns the session ID for a label, or nil. Two sessions with the same
-- label are ambiguous: refuse rather than guess.
local function find_session(label)
  local found
  for _, s in ipairs((call("session.list") or {}).sessions or {}) do
    if s.label == label then
      if found then
        fail("more than one Rex session is labelled '" .. label .. "'")
      end
      found = s.session_id
    end
  end
  return found
end

local function session_view(sid)
  call("session.attach", { session_id = sid })
  return call("session.view", { session_id = sid }) or {}
end

-- Returns the window table for a label in a session view, or nil.
local function find_window(view, label)
  local found
  for _, w in ipairs(view.windows or {}) do
    if w.label == label then
      if found then
        fail("more than one window labelled '" .. label .. "' in its Rex session")
      end
      found = w
    end
  end
  return found
end

local function window_has_block(w, block_id)
  for _, layer in ipairs(w.layers or {}) do
    for _, b in ipairs(layer.blocks or {}) do
      if b.block_id == block_id then
        return true
      end
    end
  end
  return false
end

local function block_node(pane)
  local options = { cwd = a.cwd }
  -- Typed into an interactive shell, like tmux send-keys: when the program
  -- exits the pane stays open as a shell in the worktree.
  if pane.command ~= nil and pane.command ~= "" then
    options.initial_input = pane.command .. "\n"
  end
  return { block = { flavor = SHELL_FLAVOR, label = pane.title, options = options } }
end

-- Right column: panes[i..n] stacked top to bottom, each sized by its weight.
local function side_chain(panes, i)
  if i == #panes then
    return block_node(panes[i])
  end
  local rest = 0
  for j = i, #panes do
    rest = rest + panes[j].size
  end
  return {
    split = {
      direction = "vertical",
      ratio = panes[i].size / rest,
      before = block_node(panes[i]),
      after = side_chain(panes, i + 1),
    },
  }
end

local function build_layout(panes, main_pct)
  if #panes == 1 then
    return block_node(panes[1])
  end
  return {
    split = {
      direction = "horizontal",
      ratio = main_pct / 100,
      before = block_node(panes[1]),
      after = side_chain(panes, 2),
    },
  }
end

local op = a.op
if op == "find" then
  local sid = find_session(a.session)
  if sid then
    local w = find_window(session_view(sid), a.window)
    if w then
      print(w.window_id)
    end
  end
elseif op == "list" then
  local sid = find_session(a.session)
  if sid then
    for _, w in ipairs(session_view(sid).windows or {}) do
      print(w.label)
    end
  end
elseif op == "create" then
  local panes = a.panes or {}
  if #panes == 0 then
    fail("create: no panes in the layout")
  end
  local layout = build_layout(panes, a.main_pct or 67)
  local sid = find_session(a.session)
  local window_id, block_ids
  -- Both calls are atomic: if any block fails to start, the server creates
  -- nothing, so a failed create never leaves a half-built window behind.
  if sid then
    session_view(sid)
    local r = call("session.new_window", { session_id = sid, window_label = a.window, layout = layout })
    window_id, block_ids = r.window_id, r.block_ids
  else
    local r = call("session.create", {
      label = a.session,
      initial_windows = { { window_label = a.window, layout = layout } },
    })
    sid = r.session_id
    local w = (r.initial_windows or {})[1] or {}
    window_id, block_ids = w.window_id, w.block_ids
  end
  -- block_ids are in layout order: main, then the side panes top to bottom,
  -- i.e. the same order as panes. The first block has focus already.
  local focus = a.focus or 1
  if focus ~= 1 and block_ids and block_ids[focus] then
    session_view(sid)
    call("session.focus_block", { session_id = sid, block_id = block_ids[focus] })
  end
  print(window_id)
elseif op == "focus" then
  local sid = find_session(a.session)
  local w = sid and find_window(session_view(sid), a.window)
  if not w then
    fail("no window '" .. tostring(a.window) .. "' in Rex session '" .. tostring(a.session) .. "'")
  end
  call("session.focus_window", { session_id = sid, window_id = w.window_id })
elseif op == "show" then
  -- Makes a connected Rex app show the window, even when it is looking at
  -- another session (focus alone only changes the session's active window).
  -- The app performs `session.select` itself; it only accepts requests from
  -- other connections when Remote Control is on in its settings. Prints one
  -- line: shown | noclient | missing | refused <reason>.
  local sid = find_session(a.session)
  local w = sid and find_window(session_view(sid), a.window)
  if not w then
    fail("no window '" .. tostring(a.window) .. "' in Rex session '" .. tostring(a.session) .. "'")
  end
  local clients = (call("client.list") or {}).clients or {}
  local function has_session(c, id)
    for _, s in ipairs(c.session_ids or {}) do
      if s == id then return true end
    end
    return false
  end
  -- The session the caller runs in, so the app the user is looking at wins
  -- over other connected apps.
  local caller_sid
  if a.caller_block and a.caller_block ~= "" then
    for _, s in ipairs((call("session.list") or {}).sessions or {}) do
      local ok, v = pcall(session_view, s.session_id)
      if ok and v then
        for _, cw in ipairs(v.windows or {}) do
          if window_has_block(cw, a.caller_block) then caller_sid = s.session_id end
        end
      end
    end
  end
  local target
  if a.client and a.client ~= "" then
    -- An explicitly named client (REX_CLIENT): an ID or a label, any kind.
    for _, c in ipairs(clients) do
      if c.client_id == a.client or (c.info or {}).label == a.client then target = c.client_id end
    end
    if not target then
      print("missing")
      return
    end
  else
    local first, in_caller, in_target
    for _, c in ipairs(clients) do
      if (c.info or {}).kind == "app" and c.connection_state ~= "lost" then
        first = first or c.client_id
        if caller_sid and has_session(c, caller_sid) then in_caller = in_caller or c.client_id end
        if has_session(c, sid) then in_target = in_target or c.client_id end
      end
    end
    target = in_caller or in_target or first
  end
  if not target then
    print("noclient")
    return
  end
  local _, err = rex.call("client.perform", {
    client_id = target,
    action = "session.select",
    args = { session_id = sid, window_id = w.window_id },
    timeout_ms = 5000,
  })
  if err then
    print("refused " .. tostring(err))
  else
    print("shown")
  end
elseif op == "close" then
  local sid = find_session(a.session)
  local w = sid and find_window(session_view(sid), a.window)
  if not w then
    print("absent")
  elseif a.self_block and a.self_block ~= "" and window_has_block(w, a.self_block) then
    -- The caller runs in this window: closing it now would kill the caller
    -- mid-command. It closes the window again (without self_block) on exit.
    print("deferred")
  else
    call("session.close_window", { session_id = sid, window_id = w.window_id })
    print("closed")
  end
else
  fail("unknown op '" .. tostring(op) .. "'")
end
