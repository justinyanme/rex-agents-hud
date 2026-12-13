local M = {}

M.DEFAULT_AGENTS = {
  "pi",
  "agy",
  "claude",
  "codex",
  "opencode",
  "amp",
  "aider",
  "gemini",
  "crush",
}

local STATE_PRIORITY = {
  blocked = 1,
  error   = 2,
  done    = 3,
  working = 4,
  idle    = 5,
  unknown = 6,
}

local STATE_ICON = {
  blocked = "star",
  error   = "star",
  done    = "code",
  working = "clock",
  idle    = "terminal",
  unknown = "terminal",
}

local TERMINAL_CREATOR = "com.superlogical.terminal"

local function build_agent_set(list)
  local set = {}
  for _, name in ipairs(list or M.DEFAULT_AGENTS) do
    set[string.lower(name)] = name
  end
  if set.agy then
    set.antigravity = set.antigravity or set.agy
    set["antigravity-cli"] = set["antigravity-cli"] or set.agy
  end
  return set
end

local function basename(path)
  if not path or path == "" then return nil end
  local trimmed = path:gsub("/+$", "")
  if trimmed == "" then return "/" end
  return trimmed:match("([^/]+)$") or trimmed
end

local function normalize_proc_token(value)
  if not value or value == "" then return nil end
  local base = basename(value)
  if not base then return nil end
  base = base:gsub("^%-+", "")
  return string.lower(base)
end

local function match_process(proc, agent_set)
  if not proc then return nil end
  for _, field in ipairs({ "argv0", "name", "script", "invoked_path", "path" }) do
    local token = normalize_proc_token(proc[field])
    if token and agent_set[token] then
      return agent_set[token]
    end
  end
  return nil
end

local function detect_agent_from_process(proc_info, agent_set)
  if not proc_info then return nil, nil end

  local matched = match_process(proc_info.foreground, agent_set)
  if matched then
    local cwd = proc_info.foreground and proc_info.foreground.cwd
    return matched, cwd
  end

  if type(proc_info.ancestors) == "table" then
    for _, anc in ipairs(proc_info.ancestors) do
      local anc_match = match_process(anc, agent_set)
      if anc_match then
        local cwd = anc.cwd or (proc_info.foreground and proc_info.foreground.cwd)
        return anc_match, cwd
      end
    end
  end

  return nil, nil
end

local function pick_best_status(status_info)
  if not status_info or type(status_info.records) ~= "table" or #status_info.records == 0 then
    return {
      state      = "unknown",
      kind       = nil,
      progress   = nil,
      app        = nil,
      title      = nil,
      msg        = nil,
      updated_at = "",
    }
  end

  local best = nil
  local best_prio = 999
  local best_time = ""

  for _, rec in ipairs(status_info.records) do
    local state = rec.state or "idle"
    local prio = STATE_PRIORITY[state] or STATE_PRIORITY.idle
    local updated = rec.updated_at or ""
    if prio < best_prio or (prio == best_prio and updated > best_time) then
      best = rec
      best_prio = prio
      best_time = updated
    end
  end

  return {
    state      = best.state or "idle",
    kind       = best.kind,
    progress   = best.progress,
    app        = best.effective_app or best.app,
    title      = best.title,
    msg        = best.msg,
    updated_at = best.updated_at or "",
  }
end

local function sanitize_inline(text)
  if not text or text == "" then return nil end
  local clean = text:gsub("[\r\n]+", " "):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
  if clean == "" then return nil end
  if #clean > 64 then
    clean = clean:sub(1, 61) .. "..."
  end
  return clean
end

local function is_default_window_label(label)
  if not label or label == "" then return true end
  return label:match("^Window %x%x%x%x%x%x+$") ~= nil
end

local function format_detail(status)
  local state = status.state or "unknown"
  if state == "blocked" then
    if status.kind and status.kind ~= "" then
      return "Blocked (" .. status.kind .. ")"
    end
    return "Blocked"
  elseif state == "error" then
    return "Error"
  elseif state == "working" then
    if type(status.progress) == "number" then
      return string.format("Working %d%%", math.floor(status.progress + 0.5))
    end
    return "Working"
  elseif state == "done" then
    return "Done"
  elseif state == "idle" then
    return "Idle"
  else
    return "Unknown"
  end
end

function M.collect_agents(ctx, opts)
  opts = opts or {}
  local agent_set = build_agent_set(opts.agents)
  local entries = {}

  local listed, err = rex.call("session.list")
  if not listed or type(listed.sessions) ~= "table" then
    return entries, err
  end

  for s_idx, sess in ipairs(listed.sessions) do
    local view = rex.call("session.view", { session_id = sess.session_id })
    if view and type(view.windows) == "table" then
      local session_label = (view.label and view.label ~= "") and view.label or sess.session_id
      for w_idx, win in ipairs(view.windows) do
        local window_label = (win.label and win.label ~= "") and win.label or nil
        if type(win.layers) == "table" then
          for _, layer in ipairs(win.layers) do
            if type(layer.blocks) == "table" then
              for b_idx, blk in ipairs(layer.blocks) do
                if blk.creator_name == TERMINAL_CREATOR then
                  local proc_info = rex.call("block.method", {
                    session_id = sess.session_id,
                    block_id   = blk.block_id,
                    method     = "process",
                    args       = {},
                  })
                  local status_info = rex.call("block.method", {
                    session_id = sess.session_id,
                    block_id   = blk.block_id,
                    method     = "program_status",
                    args       = {},
                  })

                  local status = pick_best_status(status_info)
                  local agent_name, cwd = detect_agent_from_process(proc_info, agent_set)

                  if not agent_name and status.app then
                    local app_key = normalize_proc_token(status.app)
                    if app_key and agent_set[app_key] then
                      agent_name = agent_set[app_key]
                      cwd = proc_info and proc_info.foreground and proc_info.foreground.cwd
                    end
                  end

                  if agent_name then
                    table.insert(entries, {
                      id            = sess.session_id .. "|" .. blk.block_id,
                      session_id    = sess.session_id,
                      session_label = session_label,
                      window_id     = win.window_id,
                      window_label  = window_label,
                      block_id      = blk.block_id,
                      block_label   = blk.label,
                      agent         = agent_name,
                      cwd           = cwd,
                      status        = status,
                      is_current    = (ctx and ctx.block_id == blk.block_id) or false,
                      s_idx         = s_idx,
                      w_idx         = w_idx,
                      b_idx         = b_idx,
                    })
                  end
                end
              end
            end
          end
        end
      end
    end
  end

  table.sort(entries, function(a, b)
    local pa = STATE_PRIORITY[a.status.state] or STATE_PRIORITY.unknown
    local pb = STATE_PRIORITY[b.status.state] or STATE_PRIORITY.unknown
    if pa ~= pb then return pa < pb end
    if a.status.updated_at ~= b.status.updated_at then
      return a.status.updated_at > b.status.updated_at
    end
    if a.s_idx ~= b.s_idx then return a.s_idx < b.s_idx end
    if a.w_idx ~= b.w_idx then return a.w_idx < b.w_idx end
    return a.b_idx < b.b_idx
  end)

  return entries, nil
end

function M.build_pick_items(entries)
  if #entries == 0 then
    return {
      {
        id       = "__empty__",
        title    = "No running coding agents",
        subtitle = "Start pi, claude, codex, etc. in any Rex pane",
        icon     = "terminal",
      },
    }
  end

  local items = {}
  for _, e in ipairs(entries) do
    local project = basename(e.cwd) or e.session_label
    local title
    if e.block_label and e.block_label ~= "" and e.block_label ~= "shell" then
      title = project .. " · " .. e.block_label
    else
      title = project
    end

    local session_ctx = e.session_label
    if e.window_label and not is_default_window_label(e.window_label) then
      session_ctx = session_ctx .. " / " .. e.window_label
    end

    local sub_parts = { e.agent, session_ctx }
    local note = sanitize_inline(e.status.msg) or sanitize_inline(e.status.title)
    if note then
      table.insert(sub_parts, note)
    end
    if e.is_current then
      table.insert(sub_parts, "current")
    end

    table.insert(items, {
      id       = e.id,
      title    = title,
      subtitle = table.concat(sub_parts, " · "),
      detail   = format_detail(e.status),
      icon     = STATE_ICON[e.status.state] or "terminal",
    })
  end
  return items
end

function M.register(opts)
  opts = opts or {}
  local action_name = opts.action_name or "agent_list"
  local shortcut    = opts.shortcut

  rex.action{
    name        = action_name,
    title       = "Agents: Switch to Agent…",
    description = "List running coding agents across sessions sorted by attention priority and jump to one.",
    run         = function(ctx)
      local entries = M.collect_agents(ctx, opts)
      local items = M.build_pick_items(entries)

      local by_id = {}
      for _, e in ipairs(entries) do
        by_id[e.id] = e
      end

      local chosen_id = rex.ui.pick{
        title       = "Running Agents",
        placeholder = "Filter agents…",
        items       = items,
      }
      if not chosen_id or chosen_id == "__empty__" then
        return
      end

      local target = by_id[chosen_id]
      if not target then return end

      rex.call("session.focus_block", {
        session_id = target.session_id,
        block_id   = target.block_id,
      })

      if not ctx or ctx.session_id ~= target.session_id then
        pcall(rex.client.queue, "session.select", {
          session_id = target.session_id,
          window_id  = target.window_id,
        })
      end
    end,
  }

  if shortcut and shortcut ~= "" then
    rex.bind(shortcut, action_name)
  end
end

return M
