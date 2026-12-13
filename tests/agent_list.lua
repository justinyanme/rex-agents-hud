-- Run from the repo root with nvim --headless -u NONE -l tests/agent_list.lua
local agents = dofile("agent_list.lua")
local processes = {
  { foreground = { argv0 = "codex" } },
  { foreground = { argv0 = "agy" } },
  { foreground = { name = "sh" }, ancestors = { { path = "/bin/antigravity-cli" } } },
  { foreground = { name = "antigravity" } },
  { foreground = { name = "node", argv0 = "pi" } },
  { foreground = { name = "node", script = "/bin/pi" } },
  { foreground = { name = "node" } },
  { foreground = { name = "zsh" } },
}
local blocks = {}
for i in ipairs(processes) do
  blocks[i] = { block_id = i, creator_name = "com.superlogical.terminal" }
end
rex = { call = function(method, args)
  if method == "session.list" then return { sessions = { { session_id = "test" } } } end
  if method == "session.view" then return { windows = { { layers = { { blocks = blocks } } } } } end
  if args.method == "process" then return processes[args.block_id] end
end }

local function names(opts)
  local result = {}
  for _, entry in ipairs(agents.collect_agents(nil, opts)) do
    table.insert(result, entry.agent)
  end
  return table.concat(result, ",")
end
local actual = names()
assert(actual == "codex,agy,agy,agy,pi,pi", "Detected " .. actual)
assert(names({ agents = { "codex" } }) == "codex")
