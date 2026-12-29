-- Loaded directly by core.transactions, before plugin initialization.
local function apply(_, payload, ctx)
  local json = require "core.json"

  if type(payload) ~= "table"
    or type(payload.token) ~= "string"
    or #payload.token ~= 64
    or not payload.token:match("^%x+$")
    or (payload.name ~= "ppm." .. ARCH .. ".exe" and payload.name ~= "ppm.exe")
  then
    return nil, { message = "Invalid Plugin Manager startup request" }
  end

  local updates = USERDIR .. "/ppm-updates"
  local batch = updates .. "/" .. payload.token
  -- ppm may have finished cleanup before the editor retired its claim.
  if ctx.interrupted then
    local batches, err = system.list_dir(updates)
    if not batches then return nil, { message = tostring(err), recovery_required = true } end
    local found = false
    for _, token in ipairs(batches) do
      if token == payload.token then found = true; break end
    end
    if not found then
      ctx:progress("No pending plugin changes remain")
      return true
    end
  end

  local root = payload.bundled and DATADIR or USERDIR
  local argv = {
    root .. PATHSEP .. "plugins" .. PATHSEP .. "plugin_manager" .. PATHSEP .. payload.name,
    "apply-pending", payload.token,
    "--userdir=" .. USERDIR, "--datadir=" .. DATADIR,
    "--binary=" .. EXEFILE, "--mod-version=" .. MOD_VERSION_STRING,
    "--assume-yes", "--json", "--quiet", "--progress"
  }

  if payload.cachedir then argv[#argv + 1] = "--cachedir=" .. payload.cachedir end
  if payload.ssl_certs then argv[#argv + 1] = "--ssl-certs=" .. payload.ssl_certs end
  if payload.force then argv[#argv + 1] = "--force" end

  ctx:progress(ctx.interrupted and "Recovering interrupted plugin changes" or "Processing queued plugin changes")
  local proc, err = process.start(argv, { stderr = process.REDIRECT_STDOUT })
  if not proc then
    if PLATFORM ~= "Windows" then return nil, { message = tostring(err) } end
    return nil, {
      message = tostring(err), retry = true,
      recovery_required = system.get_file_info(batch .. "/applying") ~= nil
    }
  end

  -- ppm writes one JSON message per line; a read may stop halfway through one.
  local buffer, message, code = "", nil, nil
  repeat
    local chunk = proc:read_stdout(8192)
    buffer = buffer .. (chunk or "")

    while buffer:find("\n", 1, true) do
      local line, rest = buffer:match("^([^\n]*)\n(.*)$")
      buffer = rest

      local ok, value = pcall(json.decode, line)
      if ok and type(value) == "table" and value.progress then
        ctx:progress(
          value.progress.label,
          value.progress.percent,
          value.progress.detail
        )
      elseif ok and type(value) == "table" and value.error then
        message, code = value.error, value.code
      elseif not message then
        message = line
      end
    end

    if (not chunk or chunk == "") and proc:running() then
      system.sleep(0.01)
      ctx:yield()
    end
  until not chunk and not proc:running()

  if proc:returncode() == 0 then return true end

  message = message or (buffer ~= "" and buffer) or "ppm could not apply the staged changes"
  -- Never load plugins or allow edits while rollback is incomplete.
  if system.get_file_info(batch .. "/applying") then
    return nil, { message = message, recovery_required = true }
  end

  if code == "prepare_failed" then
    return nil, {
      retry = true,
      message = message ..
        "\nNo plugin changes were applied. Edit or cancel the selection in Plugin Manager, or reopen Pragtical to retry."
    }
  end

  if code == "file_in_use" then
    return nil, {
      retry = true,
      message = message ..
        "\nAnother Pragtical instance, language server, or media player may still be using this file." ..
        "\nClose the program using it, quit all Pragtical instances, then reopen Pragtical." ..
        "\nYour update is still queued and will retry automatically on the next full launch."
    }
  end

  -- A failed check or a completed rollback leaves the batch safe to edit.
  if PLATFORM == "Windows" and (system.get_file_info(batch .. "/plan.json")
    or system.get_file_info(batch .. "/committed")) then
    return nil, {
      retry = true,
      message = message .. "\nEdit or cancel pending changes in Plugin Manager, or reopen Pragtical to retry."
    }
  end
  return nil, { message = message }
end

-- apply-pending restores interrupted moves before replaying the saved plan.
if PLATFORM == "Windows" then return apply, apply end
return apply
