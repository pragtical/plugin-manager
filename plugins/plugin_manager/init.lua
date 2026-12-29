-- mod-version:3.16.0 --priority:5

local core = require "core"
local common = require "core.common"
local config = require "core.config"
local command = require "core.command"
local json = require "core.json"
local keymap = require "core.keymap"


local PluginManager = {
  last_refresh = nil,
  requires_restart = false
}
local binary_extension = (PLATFORM == "Windows" and ".exe" or (PLATFORM == "Android" and ".so" or ""))
config.plugins.plugin_manager = common.merge({
  ppm_binary_name = "ppm." .. ARCH .. binary_extension,
  ppm_binary_path = nil,
  show_libraries = false,
  -- Restarts the plugin manager on changes.
  restart_on_change = true,
  -- Path to a local copy of all repositories.
  cachdir = nil,
  -- Path to the folder that holds user-specified plugins.
  userdir = USERDIR,
  -- Path to ssl certificate directory or bunde. Nil will auto-detect.
  ssl_certs = nil,
  -- Whether or not to force install things.
  force = false,
  -- Dumps commands that run to stdout, as well as responses from ppm.
  debug = false,
  -- A list of addons to apply to the system bottle.
  addons = nil
}, config.plugins.plugin_manager)

if not config.plugins.plugin_manager.ppm_binary_path then
  local paths = {
    USERDIR .. PATHSEP .. "plugins" .. PATHSEP .. "plugin_manager" .. PATHSEP .. config.plugins.plugin_manager.ppm_binary_name,
    USERDIR .. PATHSEP .. "plugins" .. PATHSEP .. "plugin_manager" .. PATHSEP .. "ppm" .. binary_extension,
    DATADIR .. PATHSEP .. "plugins" .. PATHSEP .. "plugin_manager" .. PATHSEP .. config.plugins.plugin_manager.ppm_binary_name,
    DATADIR .. PATHSEP .. "plugins" .. PATHSEP .. "plugin_manager" .. PATHSEP .. "ppm" .. binary_extension,
  }
  local path, s = os.getenv("PATH"), 1
  while true do
    local _, e = path:find(":", s)
    table.insert(paths, path:sub(s, e and (e-1) or #path) .. PATHSEP .. config.plugins.plugin_manager.ppm_binary_name)
    table.insert(paths, path:sub(s, e and (e-1) or #path) .. PATHSEP .. "ppm" .. binary_extension)
    if not e then break end
    s = e + 1
  end
  for i, path in ipairs(paths) do
    if system.get_file_info(path) then
      config.plugins.plugin_manager.ppm_binary_path = path
      break
    end
  end
end
if not config.plugins.plugin_manager.ppm_binary_path then error("can't find ppm binary, please supply one with config.plugins.plugin_manager.ppm_binary_path") end

local Promise = { }
function Promise:__index(idx) return rawget(self, idx) or Promise[idx] end
function Promise.new(result) return setmetatable({ result = result, success = nil, _done = { }, _fail = { } }, Promise) end
function Promise:done(done) if self.success == true then done(self.result) else table.insert(self._done, done) end return self end
function Promise:fail(fail) if self.success == false then fail(self.result) else table.insert(self._fail, fail) end return self end
function Promise:resolve(result) self.result = result self.success = true for i,v in ipairs(self._done) do v(result) end return self end
function Promise:reject(result) self.result = result self.success = false for i,v in ipairs(self._fail) do v(result) end return self end
function Promise:forward(promise) self:done(function(data) promise:resolve(data) end) self:fail(function(data) promise:reject(data) end) return self end

local function join(joiner, t) local s = "" for i,v in ipairs(t) do if i > 1 then s = s .. joiner end s = s .. v end return s end

local function decode_response(data)
  local ok, result, err = pcall(json.decode, data)
  if not ok then return nil, result end
  if type(result) ~= "table" then return nil, err or "invalid ppm JSON response" end
  return result
end

local running_processes = {}
local startup_handler = "plugins.plugin_manager.apply_updates"
local transactions
if PLATFORM == "Windows" then
  local ok, module = pcall(require, "core.transactions")
  if ok then transactions = module end
end
local default_arguments = {
  "--mod-version=" .. (rawget(_G, "MOD_VERSION_STRING") or MOD_VERSION),
  "--datadir=" .. DATADIR,
  "--binary=" .. EXEFILE,
  "--assume-yes"
}
if config.plugins.plugin_manager.ssl_certs then table.insert(default_arguments, "--ssl-certs=" .. config.plugins.plugin_manager.ssl_certs) end
if config.plugins.plugin_manager.force then table.insert(default_arguments, "--force") end

local function extract_progress(chunk)
  local newline = chunk:find("\n")
  if not newline then return nil, chunk end
  local line = chunk:sub(1, newline - 1)
  if line:find("^{\"progress\"") then
    return line, chunk:sub(newline + 1)
  end
  return nil, chunk
end

local function drain_progress(chunk, options)
  while true do
    local progress_line
    progress_line, chunk = extract_progress(chunk)
    if not progress_line then break end
    if options.progress then
      local decoded, err = decode_response(progress_line)
      local progress = decoded and decoded.progress
      if type(progress) == "table" then
        -- core.json preserves long numeric tokens as marked strings.
        local percent = progress.percent
        if type(percent) == "string" and json.number_flag
          and percent:sub(1, #json.number_flag) == json.number_flag then
          progress.percent = tonumber(percent:sub(#json.number_flag + 1))
        end
        options.progress(progress)
      else
        core.error("invalid ppm progress response: %s", err or "missing progress object")
      end
    end
  end
  return chunk
end

local function read_stderr(proc)
  local chunks = {}
  while true do
    local chunk = proc:read_stderr(2048)
    if not chunk or #chunk == 0 then break end
    table.insert(chunks, chunk)
  end
  return table.concat(chunks)
end

local function run(cmd, options)
  options = options or {}
  table.insert(cmd, 1, config.plugins.plugin_manager.ppm_binary_path)
  table.insert(cmd, "--json")
  table.insert(cmd, "--quiet")
  table.insert(cmd, "--progress")
  if options.cachedir then table.insert(cmd, "--cachedir=" .. options.cachedir) end
  table.insert(cmd, "--userdir=" .. (options.userdir or USERDIR))
  for i,v in ipairs(default_arguments) do table.insert(cmd, v) end
  local proc = process.start(cmd)
  if config.plugins.plugin_manager.debug then for i, v in ipairs(cmd) do io.stdout:write((i > 1 and " " or "") .. v) end io.stdout:write("\n") io.stdout:flush() end
  local promise = Promise.new()
  table.insert(running_processes, { proc, promise, "", cmd, options, "" })
  if #running_processes == 1 then
    core.add_thread(function()
      while #running_processes > 0 do
        local still_running_processes = {}
        local has_chunk = false
        local i = 1
        while i < #running_processes + 1 do
          local v = running_processes[i]
          local still_running = true
          local stderr = read_stderr(v[1])
          v[6] = v[6] .. stderr
          if #stderr > 0 then has_chunk = true end
          while true do
            local chunk = v[1]:read_stdout(2048)
            if config.plugins.plugin_manager.debug and chunk ~= nil then io.stdout:write(chunk) io.stdout:flush() end
            if chunk and #chunk == 0 then break end
            if chunk ~= nil and #chunk > 0 then
              v[3] = v[3] .. chunk
              v[3] = drain_progress(v[3], v[5])
              has_chunk = true
            else
              still_running = false
              v[3] = drain_progress(v[3], v[5])
              if v[1]:returncode() == 0 then
                if v[4][2] == "upgrade" and #v[3] > 0 then
                  local response = decode_response(v[3])
                  for _, warning in ipairs(response and response.warnings or {}) do
                    if type(warning) == "string" and warning:find("^Skipping protected ") then core.warn("%s", warning) end
                  end
                end
                v[2]:resolve(v[3])
              else
                local err = v[6] .. read_stderr(v[1])
                if #err == 0 then err = "ppm exited with code " .. tostring(v[1]:returncode()) end
                core.error("error running %s: %s", join(" ", v[4]), err)
                local result = decode_response(err)
                v[2]:reject(result and result.error or err)
              end
              break
            end
          end
          if still_running then
            table.insert(still_running_processes, v)
          end
          i = i + 1
        end
        running_processes = still_running_processes
        coroutine.yield(has_chunk and 0.001 or 0.05)
      end
    end)
  end
  return promise
end


function PluginManager:refresh(options)
  local prom = Promise.new()
  if transactions then self.pending, self.pending_error = transactions.get(startup_handler) end
  local cmd = { "list" }
  if self.pending and self.pending.state ~= "in_progress" then
    table.insert(cmd, "--pending=" .. self.pending.payload.token)
  end
  if not config.plugins.plugin_manager.show_libraries then
    table.insert(cmd, "--type")
    table.insert(cmd, "!library")
  end
  run(cmd, options):done(function(addons)
    local decoded, err = decode_response(addons)
    if not decoded or type(decoded.addons) ~= "table" then
      prom:reject(err or "invalid ppm addon listing")
      return
    end
    self.addons = decoded.addons
    table.sort(self.addons, function(a,b) return a.id < b.id end)
    self.valid_addons = {}
    local special_addons = {}
    for i, addon in ipairs(self.addons) do
      if addon.id == "plugin_manager" and (addon.status == "installed" or addon.status == "orphan" or addon.status == "upgradable"
        or addon.status == "local" or addon.status == "modified") then
        addon.status = "special"
        special_addons[addon.id] = true
      end
    end
    for i, addon in ipairs(self.addons) do
      if special_addons[addon.id] and addon.status ~= "special" then
        -- Hide repository candidates for protected addons managed by the UI itself.
      elseif addon.status ~= "incompatible" then
        table.insert(self.valid_addons, addon)
      end
    end
    self.last_refresh = os.time()
    core.redraw = true
    prom:resolve(addons)
    run({ "repo", "list" }, options):done(function(repositories)
      local decoded, err = decode_response(repositories)
      if decoded and type(decoded.repositories) == "table" then
        self.repositories = decoded.repositories
      else
        core.error("invalid ppm repository listing: %s", err or "missing repositories object")
      end
    end)
  end):fail(function(err) prom:reject(err) end)
  return prom
end


local function finish_plugin_changes(plugin_manager, options, promise, result)
  if (options.restart == nil and config.plugins.plugin_manager.restart_on_change) or options.restart then
    -- Resolve first so views can save completed selections before the Lua state is replaced.
    promise:resolve(result)
    command.perform("core:restart")
  else
    plugin_manager:refresh(options):forward(promise)
  end
end

local function update_pending_rows(result)
  local removed, replacements = {}, {}
  for _, id in ipairs(result.removed or {}) do removed[id] = true end
  for _, name in ipairs({ "addons", "valid_addons" }) do
    local list = PluginManager[name]
    if list then
      list = common.merge({}, list)
      for i, addon in ipairs(list) do
        local action = addon.pending_action
        if result.pending then
          action = result.pending[addon.pending_key] or result.pending[addon.pending_source_key] or result.pending[addon.queue_key]
            or (not result.pending["except:" .. addon.id] and result.pending[addon.queue_fallback] or nil)
        elseif result.empty or removed[addon.id] then action = nil end
        if action ~= addon.pending_action then
          local copy = replacements[addon] or common.merge({}, addon)
          copy.pending_action = action
          replacements[addon], list[i] = copy, copy
        end
      end
      PluginManager[name] = list
    end
  end
end

local function queue_changes(action, args, options)
  local promise = Promise.new()
  if not transactions then
    return promise:reject("This Pragtical build cannot apply startup transactions. Close the editor and use ppm externally.")
  end
  if options.userdir and options.userdir ~= USERDIR then return promise:reject("Cannot queue changes for another profile") end
  local pending, err = transactions.get(startup_handler)
  if err or (pending and pending.state == "in_progress") then
    return promise:reject(err or "Update in progress or interrupted")
  end
  if action == "undo" and not pending then return promise:reject("No plugin changes are queued") end
  local path = config.plugins.plugin_manager.ppm_binary_path
  local name = common.basename(path)
  local bundled = path == DATADIR .. PATHSEP .. "plugins" .. PATHSEP .. "plugin_manager" .. PATHSEP .. name
  if (name ~= "ppm." .. ARCH .. ".exe" and name ~= "ppm.exe") or (not bundled and
    path ~= USERDIR .. PATHSEP .. "plugins" .. PATHSEP .. "plugin_manager" .. PATHSEP .. name) then
    return promise:reject("Startup transactions require the packaged or user-installed ppm binary")
  end
  local payload = pending and pending.payload or { name = name, bundled = bundled, cachedir = options.cachedir,
    ssl_certs = config.plugins.plugin_manager.ssl_certs, force = config.plugins.plugin_manager.force }
  if payload.cachedir ~= options.cachedir or payload.name ~= name or payload.bundled ~= bundled then
    return promise:reject("Pending changes use a different ppm configuration")
  end
  run({ "queue", payload.token or "new", action, table.unpack(args) }, options):done(function(output)
    local result = decode_response(output)
    if not result or type(result.token) ~= "string" then return promise:reject("Invalid staged batch response") end
    -- Earlier versions left failed requests visible but impossible to edit.
    -- Rearm only after ppm has accepted the edit and checked its journal.
    if pending and (result.empty or pending.state == "failed") then
      local current, read_error = transactions.get(startup_handler)
      if not current or current.payload.token ~= result.token or current.state ~= pending.state then
        return promise:reject(read_error or "The pending batch has changed")
      end
      local ok, remove_error = transactions.remove(startup_handler)
      if not ok then return promise:reject(remove_error) end
    end
    if result.empty then
      run({ "discard-pending", result.token }, options)
    elseif not pending or pending.state == "failed" then
      payload.token = result.token
      local ok, register_error = transactions.register(startup_handler, { title = "Apply plugin changes", payload = payload })
      if not ok then
        if not pending then run({ "discard-pending", payload.token }, options) end
        return promise:reject(register_error)
      end
    end
    PluginManager.pending, err = transactions.get(startup_handler)
    if not result.empty and (not PluginManager.pending or PluginManager.pending.payload.token ~= result.token) then
      return promise:reject(err or "The pending batch is no longer queued")
    end
    if result.empty then core.log("No plugin changes are queued.")
    elseif action == "undo" then core.log("Removed %s from pending plugin changes.", args[1])
    else core.log("Plugin changes queued. Quit and reopen Pragtical to apply them.") end
    update_pending_rows(result)
    promise:resolve("pending")
  end):fail(function(message) promise:reject(message) end)
  return promise
end

function PluginManager:undo_pending(addon, options)
  return queue_changes("undo", { addon.id }, options or {})
end

function PluginManager:upgrade(options)
  options = options or {}
  if PLATFORM == "Windows" then return queue_changes("upgrade", {}, options) end
  local prom = Promise.new()
  if options.progress then options.progress({ label = "Checking for plugin updates..." }) end
  run({ "update" }, options):done(function()
    if options.progress then options.progress({ label = "Upgrading installed plugins..." }) end
    run({ "upgrade" }, options):done(function()
      finish_plugin_changes(self, options, prom)
    end):fail(function(arg) prom:reject(arg) end)
  end):fail(function(arg) prom:reject(arg) end)
  return prom
end


function PluginManager:check_for_updates(options)
  options = options or {}
  local prom = Promise.new()
  if options.progress then options.progress({ label = "Checking for plugin updates..." }) end
  run({ "repo", "update" }, options):done(function()
    self:refresh(options):forward(prom)
  end):fail(function(arg) prom:reject(arg) end)
  return prom
end


function PluginManager:purge(options)
  return run({ "purge" }, options)
end


function PluginManager:add(url, options)
  options = options or {}
  local promise = Promise.new()
  if options.progress then options.progress({ label = "Adding repository..." }) end
  run({ "repo", "add", url }, options):done(function()
    self:refresh(options):forward(promise)
  end):fail(function(arg) promise:reject(arg) end)
  return promise
end


function PluginManager:remove(url, options)
  options = options or {}
  local promise = Promise.new()
  if options.progress then options.progress({ label = "Removing repository..." }) end
  run({ "repo", "rm", url }, options):done(function()
    self:refresh(options):forward(promise)
  end):fail(function(arg) promise:reject(arg) end)
  return promise
end


function PluginManager:get_addons(options)
  local prom = Promise.new()
  if self.addons then
    prom:resolve(self.addons)
  else
    self:refresh(options):done(function()
      prom:resolve(self.addons)
    end):fail(function(arg) prom:reject(arg) end)
  end
  return prom
end

local function run_stateful_plugin_command(plugin_manager, cmd, args, options)
  options = options or {}
  if PLATFORM == "Windows" then
    if args[#args] == "--reinstall" then table.remove(args); cmd = "reinstall" end
    return queue_changes(cmd, args, options)
  end
  local promise = Promise.new()
  if options.progress then
    local labels = {
      install = args[#args] == "--reinstall" and "Reinstalling plugins..." or "Installing plugins...",
      uninstall = "Uninstalling plugins..."
    }
    options.progress({ label = labels[cmd] or "Applying plugin changes..." })
  end
  run({ cmd, table.unpack(args) }, options):done(function(result)
    finish_plugin_changes(plugin_manager, options, promise, result)
  end):fail(function(arg)
    promise:reject(arg)
  end)
  return promise
end


local function addon_arguments(addons, include_version)
  local args, indices = {}, {}
  for _, addon in ipairs(addons) do
    local arg = addon.id .. (include_version and addon.version and (":" .. addon.version) or "")
    if indices[addon.id] then
      args[indices[addon.id]] = arg
    else
      args[#args + 1] = arg
      indices[addon.id] = #args
    end
  end
  assert(#args > 0, "no addons selected")
  return args
end

function PluginManager:install_many(addons, options)
  return run_stateful_plugin_command(self, "install", addon_arguments(addons, true), options)
end

function PluginManager:upgrade_many(addons, options)
  options = options or {}
  local args = addon_arguments(addons, false)
  if PLATFORM == "Windows" then return queue_changes("upgrade", args, options) end
  local promise = Promise.new()
  if options.progress then options.progress({ label = "Checking for plugin updates..." }) end
  run({ "update" }, options):done(function()
    -- Let ppm resolve the latest compatible candidates after updating metadata.
    run_stateful_plugin_command(self, "install", args, options):forward(promise)
  end):fail(function(arg) promise:reject(arg) end)
  return promise
end

function PluginManager:uninstall_many(addons, options)
  return run_stateful_plugin_command(self, "uninstall", addon_arguments(addons, false), options)
end

function PluginManager:install(addon, options) return self:install_many({ addon }, options) end
function PluginManager:upgrade_addon(addon, options) return self:upgrade_many({ addon }, options) end
function PluginManager:reinstall(addon, options)
  return run_stateful_plugin_command(self, "install", { addon.id, "--reinstall" }, options)
end
function PluginManager:uninstall(addon, options) return self:uninstall_many({ addon }, options) end
function PluginManager:unstub(addon, options)
  options = options or {}
  local promise = Promise.new()
  if addon.path and system.get_file_info(addon.path) then
    promise:resolve(addon)
  else
    if options.progress then options.progress({ label = "Fetching plugin source..." }) end
    run({ "unstub", addon.id }, options):done(function(result)
      local decoded, err = decode_response(result)
      local unstubbed_addon = decoded and decoded.addons and decoded.addons[1]
      if type(unstubbed_addon) ~= "table" then
        promise:reject(err or "can't find source for " .. addon.id)
        return
      end
      for k,v in pairs(unstubbed_addon) do addon[k] = v end
      promise:resolve(addon)
    end):fail(function(arg) promise:reject(arg) end)
  end
  return promise
end


local function compatible_modversion(version)
  if not version then return true end
  local major, minor, patch = tostring(version):match("^(%d+)%.?(%d*)%.?(%d*)$")
  major, minor, patch = tonumber(major), tonumber(minor) or 0, tonumber(patch) or 0
  return major == MOD_VERSION_MAJOR
    and minor <= MOD_VERSION_MINOR
    and (minor < MOD_VERSION_MINOR or patch <= MOD_VERSION_PATCH)
end


function PluginManager:get_addon(name_and_version, options)
  local promise = Promise.new()
  self:get_addons(options):done(function(addons)
    local s = name_and_version:find(":")
    local name, version = name_and_version, nil
    if s then
      name = name_and_version:sub(1, s-1)
      version = name_and_version:sub(s+1)
    end
    local match = false
    for i, addon in ipairs(addons) do
      if addon.id == name and compatible_modversion(addon.mod_version)
        and (version == nil or tostring(addon.version) == version)
      then
        promise:resolve(addon)
        match = true
        break
      end
    end
    if not match then promise:reject() end
  end):fail(function(arg) promise:reject(arg) end)
  return promise
end

PluginManager.promise = Promise
PluginManager.view = require "plugins.plugin_manager.plugin_view"

-- This will be significantly simplified when the plugin loading monolith is broken up a bit.
if config.plugins.plugin_manager.addons then
  local target_plugin_directory = config.plugins.plugin_manager.addon_directory or (USERDIR .. PATHSEP .. "projects" .. PATHSEP .. common.basename(system.absolute_path(".")))

  local function replace_string(str, text, replace)
    local offset = 1
    local result = ""
    while true do
      local s,e = str:find(text, offset, true)
      if s then
        result = result .. str:sub(offset, s - 1) .. replace
        offset = e + 1
      else
        result = result .. str:sub(offset)
        break
      end
    end
    return result
  end

  local function ppm_load_plugins()
    package.cpath = replace_string(package.cpath, USERDIR, target_plugin_directory)
    package.path = replace_string(package.path, USERDIR, target_plugin_directory)

    local no_errors = true
    local refused_list = {
      userdir = {dir = target_plugin_directory, plugins = {}}
    }
    local files, ordered = {}, {}
    for _, root_dir in ipairs {target_plugin_directory} do
      local plugin_dir = root_dir .. PATHSEP .. "plugins"
      for _, filename in ipairs(system.list_dir(plugin_dir) or {}) do
        if not files[filename] then
          table.insert(
            ordered, {file = filename}
          )
        end
        -- user plugins will always replace system plugins
        files[filename] = plugin_dir
      end
    end

    for _, plugin in ipairs(ordered) do
      local dir = files[plugin.file]
      local name = plugin.file:match("(.-)%.lua$") or plugin.file
      local details = core.get_plugin_details(dir .. PATHSEP .. plugin.file)

      plugin.valid = details ~= nil and details ~= false
      plugin.name = name
      plugin.dir = dir
      plugin.priority = details and details.priority or 100
      plugin.version_match = details and details.version_match or false
      plugin.version = details and details.version or {}
      plugin.version_string = #plugin.version > 0 and table.concat(plugin.version, ".") or "unknown"
    end

    -- sort by priority or name for plugins that have same priority
    table.sort(ordered, function(a, b)
      if a.priority ~= b.priority then
        return a.priority < b.priority
      end
      return a.name < b.name
    end)

    local load_start = system.get_time()
    for _, plugin in ipairs(ordered) do
      if plugin.valid then
        if not config.skip_plugins_version and not plugin.version_match then
          core.log_quiet(
            "Version mismatch for plugin %q[%s] from %s",
            plugin.name,
            plugin.version_string,
            plugin.dir
          )
          local rlist = plugin.dir:find(USERDIR, 1, true) == 1
            and 'userdir' or 'datadir'
          local list = refused_list[rlist].plugins
          table.insert(list, plugin)
        elseif config.plugins[plugin.name] ~= false then
          local start = system.get_time()
          local ok, loaded_plugin = core.try(require, "plugins." .. plugin.name)
          if ok then
            local plugin_version = ""
            if plugin.version_string ~= MOD_VERSION_STRING then
              plugin_version = "["..plugin.version_string.."]"
            end
            core.log_quiet(
              "Loaded plugin %q%s from %s in %.1fms",
              plugin.name,
              plugin_version,
              plugin.dir,
              (system.get_time() - start) * 1000
            )
          end
          if not ok then
            no_errors = false
          elseif config.plugins[plugin.name].onload then
            core.try(config.plugins[plugin.name].onload, loaded_plugin)
          end
        end
      end
    end
    core.log_quiet(
      "Loaded all managed plugins in %.1fms",
      (system.get_time() - load_start) * 1000
    )
    return no_errors, refused_list
  end

  local addons = {}
  local added_addons = {}
  for i,v in ipairs(config.plugins.plugin_manager.addons) do
    if type(v) == 'table' then
      local string = ""
      if v.remote then
        string = v.remote
        if v.commit or v.branch then
          string = string .. ":" .. (v.commit or v.branch)
        end
        string = string .. "@"
      end
      if not v.id then error("requires config.plugin_manager.addons entries to have an id") end
      string = string .. v.id
      if v.version then string = string .. ":" .. v.version end
      table.insert(addons, string)
      added_addons[v.id] = true
    else
      table.insert(addons, v)
      added_addons[v] = true
    end
  end
  local plugins = system.list_dir(USERDIR .. PATHSEP .. "plugins")
  run({ "apply", table.unpack(addons), }, { userdir = target_plugin_directory }):done(function(status)
    local decoded, err = decode_response(status)
    if not decoded then core.error("invalid ppm apply response: %s", err)
    elseif decoded.changed then command.perform("core:restart") end
  end)
  ppm_load_plugins()
  local old_configs = {}
  for i,v in ipairs(plugins or {}) do
    local id = v:gsub("%.lua$", "")
    if config.plugins[id] ~= false and id ~= "plugin_manager" and not added_addons[id] then
      old_configs[id] = config.plugins[id]
      config.plugins[id] = false
    end
  end
end


command.add(nil, {
  ["plugin-manager:install"] = function()
    PluginManager:get_addons({ progress = PluginManager.view.progress_callback })
    core.command_view:enter("Enter plugin name", {
      submit = function(name)
        PluginManager:get_addon(name, { progress = PluginManager.view.progress_callback }):done(function(addon)
          core.log("Attempting to install plugin " .. name .. "...")
          PluginManager:install(addon, { progress = PluginManager.view.progress_callback }):done(function(result)
            if result ~= "pending" then core.log("Successfully installed plugin " .. addon.id .. ".") end
          end):fail(function(err) core.error("%s", err) end)
        end):fail(function()
          core.error("Unknown plugin " .. name .. ".")
        end)
      end,
      suggest = function(text)
        local items = {}
        if not PluginManager.addons then return end
        for i, addon in ipairs(PluginManager.addons) do
          if addon.status == "available" and compatible_modversion(addon.mod_version) then
            table.insert(items, addon.id .. ":" .. addon.version)
          end
        end
        return common.fuzzy_match(items, text)
      end
    })
  end,
  ["plugin-manager:uninstall"] = function()
    PluginManager:get_addons({ progress = PluginManager.view.progress_callback })
    core.command_view:enter("Enter plugin name", {
      submit = function(name)
        PluginManager:get_addon(name, { progress = PluginManager.view.progress_callback }):done(function(addon)
          core.log("Attempting to uninstall plugin " .. addon.id .. "...")
          PluginManager:uninstall(addon, { progress = PluginManager.view.progress_callback }):done(function(result)
            if result ~= "pending" then core.log("Successfully uninstalled plugin " .. addon.id .. ".") end
          end):fail(function(err) core.error("%s", err) end)
        end):fail(function()
          core.error("Unknown plugin " .. name .. ".")
        end)
      end,
      suggest = function(text)
        local items = {}
        if not PluginManager.addons then return end
        for i, addon in ipairs(PluginManager.addons) do
          if addon.status == "installed" then
            table.insert(items, addon.id .. ":" .. addon.version)
          end
        end
        return common.fuzzy_match(items, text)
      end
    })
  end,
  ["plugin-manager:add-repository"] = function()
    core.command_view:enter("Enter repository url", {
      submit = function(url)
        PluginManager:add(url):done(function()
          core.log("Successfully added repository " .. url .. ".")
        end)
      end
    })
  end,
  ["plugin-manager:remove-repository"] = function()
    PluginManager:get_addons({ progress = PluginManager.view.progress_callback })
    core.command_view:enter("Enter repository url", {
      submit = function(url)
        PluginManager:remove(url):done(function()
          core.log("Successfully removed repository " .. url .. ".")
        end)
      end,
      suggest = function(text)
        local items = {}
        if PluginManager.repositories then
          for i,v in ipairs(PluginManager.repositories) do
            table.insert(items, v.remote .. ":" .. (v.commit or v.branch))
          end
        end
        return common.fuzzy_match(items, text)
      end
    })
  end,
  ["plugin-manager:refresh"] = function() PluginManager:refresh({ progress = PluginManager.view.progress_callback }):done(function() core.log("Successfully refreshed plugin listing.") end) end,
  ["plugin-manager:check-for-updates"] = function()
    local view = PluginManager.view.active()
    local action = view and view:check_for_updates() or PluginManager:check_for_updates({})
    action:done(function() core.log("Successfully checked for plugin updates.") end)
  end,
  ["plugin-manager:upgrade"] = function()
    PluginManager:upgrade({ progress = PluginManager.view.progress_callback }):done(function(result)
      if result ~= "pending" then core.log("Successfully upgraded installed plugins.") end
    end):fail(function(err) core.error("%s", err) end)
  end,
  ["plugin-manager:purge"] = function() PluginManager:purge({ progress = PluginManager.view.progress_callback }):done(function() core.log("Successfully purged ppm directory.") end) end,
  ["plugin-manager:show"] = function()
    local node = core.root_view:get_active_node_default()
    node:add_view(PluginManager.view(PluginManager))
  end,
})

command.add(function() return transactions and PluginManager.pending and PluginManager.pending.state == "ready" end, {
  ["plugin-manager:quit-to-apply"] = function() command.perform("core:quit") end
})

command.add(function()
  return transactions and PluginManager.pending and PluginManager.pending.state ~= "in_progress"
end, {
  ["plugin-manager:cancel-pending"] = function()
    local pending, err = transactions.get(startup_handler)
    if not pending then core.warn("%s", err or "No pending plugin changes"); return end
    local ok, remove_error = transactions.remove(startup_handler)
    if not ok then core.error("%s", remove_error); return end
    PluginManager.pending = nil
    update_pending_rows({ empty = true })
    run({ "discard-pending", pending.payload.token }, { cachedir = pending.payload.cachedir }):done(function()
      core.log("Cancelled pending plugin changes.")
    end)
  end
})

if core.menu_view then
  core.menu_view:register({ "tools" }, {
    { id = "plugin-manager", text = "Plugin Manager…", command = "plugin-manager:show" }
  }, "plugin_manager")
end

if pcall(require, "plugins.terminal") then
  local terminal = require "plugins.terminal"
  command.add(nil, {
    ["plugin-manager:open-session"] = function()
      local arguments = { "-", "--userdir=" .. USERDIR }
      for i,v in ipairs(default_arguments) do table.insert(arguments, v) end
      local tv = terminal.class(common.merge(config.plugins.terminal, {
        shell = config.plugins.plugin_manager.ppm_binary_path,
        arguments = arguments
      }))
      core.root_view:get_active_node_default():add_view(tv)
    end
  })
end

local cli = require "core.cli"

cli.register {
  command = "pm",
  description = "Access to the plugin manager.",
  usage = "[options] [subcommands]",
  skip_arguments_check = true,
  exit_editor = true,
  execute = function()
    if not config.plugins.plugin_manager.ppm_binary_path then
      print(cli.colorize("Can't find ppm binary, please supply one with config.plugins.plugin_manager.ppm_binary_path", "red"))
    else
      local start = 0;
      for i=0, #ARGS do
        if ARGS[i] == "pm" then
          start = i + 1
          break
        end
      end
      if PLATFORM ~= "Windows" then
        local exit_code = os.execute(
          '"' .. config.plugins.plugin_manager.ppm_binary_path .. '" '
          .. '--mod-version="'..(rawget(_G, "MOD_VERSION_STRING") or MOD_VERSION)..'" '
          .. '--datadir="'..DATADIR..'" '
          .. '--userdir="'..USERDIR..'" '
          .. '--binary="'..EXEFILE..'" '
          .. table.concat(ARGS, " ", start)
        )
        os.exit(exit_code or 0)
      else
        -- handle arguments on windows
        local exit_code = os.execute(
          string.format(
            'cmd /c ""%s" --userdir="%s" --binary="%s" %s"',
            config.plugins.plugin_manager.ppm_binary_path,
            USERDIR, EXEFILE, '--mod-version="'..(rawget(_G, "MOD_VERSION_STRING") or MOD_VERSION)..'" --datadir="'..DATADIR..'" '..table.concat(ARGS, " ", start)
          )
        )
        os.exit(exit_code or 0)
      end
    end
  end
}

return PluginManager
