-- Rex native configuration
-- Symlink or copy this repository into ~/.config/rex

local function resolve_init_path()
  local src = debug and debug.getinfo(1, "S").source or ""
  src = src:gsub("^@", "")
  if src:find("/", 1, true) then
    return src
  end

  local rex_config = os.getenv("REX_CONFIG")
  if rex_config and rex_config ~= "" then
    return rex_config
  end

  local xdg = os.getenv("XDG_CONFIG_HOME")
  if xdg and xdg ~= "" then
    return xdg .. "/rex/init.lua"
  end

  return (os.getenv("HOME") or "") .. "/.config/rex/init.lua"
end

local function resolve_real_dir()
  local init_path = resolve_init_path()
  local resolved = init_path

  if rex and rex.exec then
    local res = rex.exec({"/bin/realpath", init_path})
    if not (res and res.ok and res.stdout and res.stdout ~= "") then
      res = rex.exec({"realpath", init_path})
    end
    if res and res.ok and res.stdout then
      local trimmed = res.stdout:gsub("%s+$", "")
      if trimmed ~= "" then
        resolved = trimmed
      end
    end
  end

  return resolved:match("^(.+)/[^/]+$") or "."
end

local real_dir = resolve_real_dir()

local ok, agent_list = pcall(require, "agent_list")
if not ok then
  agent_list = dofile(real_dir .. "/agent_list.lua")
end

agent_list.register{
  action_name = "agent_list",
  shortcut    = "alt+cmd+a",
}

local hud_app = "/Applications/RexAgentsHUD.app"
local hud_bin = real_dir .. "/hud/RexAgentsHUD"

rex.action{
  name        = "agent_hud",
  title       = "Agents: Toggle Floating HUD",
  description = "Show or hide the persistent floating Rex Agents HUD (launches it if not running).",
  run         = function()
    local running = rex.exec({"pgrep", "-x", "RexAgentsHUD"})
    if running and running.ok then
      rex.exec({"pkill", "-USR1", "-x", "RexAgentsHUD"})
    else
      local installed = rex.exec({"/bin/test", "-x", hud_app .. "/Contents/MacOS/RexAgentsHUD"})
      local command = installed and installed.ok and {"/usr/bin/open", hud_app} or {hud_bin}
      rex.exec.start(command, { detach = true, stdout = false, stderr = false })
    end
  end,
}
