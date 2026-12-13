-- Exercise the Rex command palette action without starting or signaling a real app.
local actions = {}
local running, installed, launched, signaled
rex = {
  action = function(action) actions[action.name] = action.run end,
  bind = function() end,
  exec = setmetatable({
    start = function(command) launched = table.concat(command, " ") end,
  }, {
    __call = function(_, command)
      local program = command[1]
      if program == "/bin/realpath" then return { ok = true, stdout = "/src/init.lua\n" } end
      if program == "pgrep" then return { ok = running } end
      if program == "pkill" then signaled = table.concat(command, " ") return end
      assert(program == "/bin/test" and command[2] == "-x")
      assert(command[3] == "/Applications/RexAgentsHUD.app/Contents/MacOS/RexAgentsHUD")
      return { ok = installed }
    end,
  }),
}

dofile("init.lua")
running, installed = false, true
actions.agent_hud()
assert(launched == "/usr/bin/open /Applications/RexAgentsHUD.app")
installed = false
actions.agent_hud()
assert(launched == "/src/hud/RexAgentsHUD")
launched, running = nil, true
actions.agent_hud()
assert(not launched and signaled == "pkill -USR1 -x RexAgentsHUD")
