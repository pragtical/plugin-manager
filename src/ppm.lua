_S = {}
for k,v in pairs(_G) do _S[k] = true end
function global(g) if #g > 0 then for i,v in ipairs(g) do rawset(_S, g[i], true) end else for k,v in pairs(g) do rawset(_G, k, v) rawset(_S, k, true) end end  end
setmetatable(_G, { __index = function(t, k) if not rawget(_S, k) then error("cannot get undefined global variable: " .. k, 2) end end, __newindex = function(t, k, v) if rawget(_S, k) then rawset(t, k, v) else error("cannot set global variable: " .. k, 2) end end })

-- Begin rxi JSON library.
global({ json = { _version = "0.1.2" } })
local encode
local escape_char_map = {
  [ "\\" ] = "\\",
  [ "\"" ] = "\"",
  [ "\b" ] = "b",
  [ "\f" ] = "f",
  [ "\n" ] = "n",
  [ "\r" ] = "r",
  [ "\t" ] = "t",
}

local escape_char_map_inv = { [ "/" ] = "/" }
for k, v in pairs(escape_char_map) do
  escape_char_map_inv[v] = k
end


local function escape_char(c)
  return "\\" .. (escape_char_map[c] or string.format("u%04x", c:byte()))
end


local function encode_nil(val)
  return "null"
end


local function encode_table(val, stack, options, depth)
  local res = {}
  stack = stack or {}

  -- Circular reference?
  if stack[val] then error("circular reference") end

  stack[val] = true

  if rawget(val, 1) ~= nil and next(val) ~= nil then
    -- Treat as array -- check keys are valid and it is not sparse
    local n = 0
    for k in pairs(val) do
      if type(k) ~= "number" then
        error("invalid table: mixed or invalid key types")
      end
      n = n + 1
    end
    if n ~= #val then
      error("invalid table: sparse array")
    end
    -- Encode
    for i, v in ipairs(val) do
      if options.pretty then
        table.insert(res, string.rep(options.indent, depth + 1) .. encode(v, stack, options, depth + 1))
      else
        table.insert(res, encode(v, stack, options, depth + 1))
      end
    end
    stack[val] = nil
    if options.pretty then
      if #res == 0 then return "[]" end
      return "[\n" ..
          table.concat(res, ",\n") .. "\n" ..
      string.rep(options.indent, depth) .. "]"
    end
    return "[" .. table.concat(res, ",") .. "]"
  else
    -- Treat as an object
    for k, v in pairs(val) do
      if type(k) ~= "string" then
        error("invalid table: mixed or invalid key types")
      end
      if options.pretty then
        table.insert(res, string.rep(options.indent, depth + 1) .. encode(k, stack, options, depth + 1) .. ": " .. encode(v, stack, options, depth + 1))
      else
        table.insert(res, encode(k, stack, options, depth + 1) .. ":" .. encode(v, stack, options, depth + 1))
      end
    end
    stack[val] = nil
    if options.pretty then
      if #res == 0 then return "{}" end
      table.sort(res)
      return "{\n" ..
        table.concat(res, ",\n") .. "\n" ..
      string.rep(options.indent, depth) .. "}"
    end
    return "{" .. table.concat(res, ",") .. "}"
  end
end


local function encode_string(val)
  return '"' .. val:gsub('[%z\1-\31\\"]', escape_char) .. '"'
end


local function encode_number(val)
  -- Check for NaN, -inf and inf
  if val ~= val or val <= -math.huge or val >= math.huge then
    error("unexpected number value '" .. tostring(val) .. "'")
  end
  return string.format("%.14g", val)
end


local type_func_map = {
  [ "nil"     ] = encode_nil,
  [ "table"   ] = encode_table,
  [ "string"  ] = encode_string,
  [ "number"  ] = encode_number,
  [ "boolean" ] = tostring,
}


encode = function(val, stack, options, depth)
  local t = type(val)
  local f = type_func_map[t]
  if f then
    return f(val, stack, options, depth)
  end
  error("unexpected type '" .. t .. "'")
end


function json.encode(val, options)
  if not options then options = {} end
  if options.pretty and not options.indent then options.indent = "  " end
  return encode(val, nil, options or {}, 0)
end

local parse

local function create_set(...)
  local res = {}
  for i = 1, select("#", ...) do
    res[ select(i, ...) ] = true
  end
  return res
end

local space_chars   = create_set(" ", "\t", "\r", "\n")
local delim_chars   = create_set(" ", "\t", "\r", "\n", "]", "}", ",")
local escape_chars  = create_set("\\", "/", '"', "b", "f", "n", "r", "t", "u")
local literals      = create_set("true", "false", "null")

local literal_map = {
  [ "true"  ] = true,
  [ "false" ] = false,
  [ "null"  ] = nil,
}


local function next_char(str, idx, set, negate)
  for i = idx, #str do
    if set[str:sub(i, i)] ~= negate then
      return i
    end
  end
  return #str + 1
end


local function decode_error(str, idx, msg)
  local line_count = 1
  local col_count = 1
  for i = 1, idx - 1 do
    col_count = col_count + 1
    if str:sub(i, i) == "\n" then
      line_count = line_count + 1
      col_count = 1
    end
  end
  error( string.format("%s at line %d col %d", msg, line_count, col_count) )
end


local function codepoint_to_utf8(n)
  -- http://scripts.sil.org/cms/scripts/page.php?site_id=nrsi&id=iws-appendixa
  local f = math.floor
  if n <= 0x7f then
    return string.char(n)
  elseif n <= 0x7ff then
    return string.char(f(n / 64) + 192, n % 64 + 128)
  elseif n <= 0xffff then
    return string.char(f(n / 4096) + 224, f(n % 4096 / 64) + 128, n % 64 + 128)
  elseif n <= 0x10ffff then
    return string.char(f(n / 262144) + 240, f(n % 262144 / 4096) + 128,
                       f(n % 4096 / 64) + 128, n % 64 + 128)
  end
  error( string.format("invalid unicode codepoint '%x'", n) )
end


local function parse_unicode_escape(s)
  local n1 = tonumber( s:sub(1, 4),  16 )
  local n2 = tonumber( s:sub(7, 10), 16 )
   -- Surrogate pair?
  if n2 then
    return codepoint_to_utf8((n1 - 0xd800) * 0x400 + (n2 - 0xdc00) + 0x10000)
  else
    return codepoint_to_utf8(n1)
  end
end


local function parse_string(str, i)
  local res = ""
  local j = i + 1
  local k = j

  while j <= #str do
    local x = str:byte(j)

    if x < 32 then
      decode_error(str, j, "control character in string")

    elseif x == 92 then -- `\`: Escape
      res = res .. str:sub(k, j - 1)
      j = j + 1
      local c = str:sub(j, j)
      if c == "u" then
        local hex = str:match("^[dD][89aAbB]%x%x\\u%x%x%x%x", j + 1)
                 or str:match("^%x%x%x%x", j + 1)
                 or decode_error(str, j - 1, "invalid unicode escape in string")
        res = res .. parse_unicode_escape(hex)
        j = j + #hex
      else
        if not escape_chars[c] then
          decode_error(str, j - 1, "invalid escape char '" .. c .. "' in string")
        end
        res = res .. escape_char_map_inv[c]
      end
      k = j + 1

    elseif x == 34 then -- `"`: End of string
      res = res .. str:sub(k, j - 1)
      return res, j + 1
    end

    j = j + 1
  end

  decode_error(str, i, "expected closing quote for string")
end


local function parse_number(str, i)
  local x = next_char(str, i, delim_chars)
  local s = str:sub(i, x - 1)
  local n = tonumber(s)
  if not n then
    decode_error(str, i, "invalid number '" .. s .. "'")
  end
  return n, x
end


local function parse_literal(str, i)
  local x = next_char(str, i, delim_chars)
  local word = str:sub(i, x - 1)
  if not literals[word] then
    decode_error(str, i, "invalid literal '" .. word .. "'")
  end
  return literal_map[word], x
end


local function parse_array(str, i)
  local res = {}
  local n = 1
  i = i + 1
  while 1 do
    local x
    i = next_char(str, i, space_chars, true)
    -- Empty / end of array?
    if str:sub(i, i) == "]" then
      i = i + 1
      break
    end
    -- Read token
    x, i = parse(str, i)
    res[n] = x
    n = n + 1
    -- Next token
    i = next_char(str, i, space_chars, true)
    local chr = str:sub(i, i)
    i = i + 1
    if chr == "]" then break end
    if chr ~= "," then decode_error(str, i, "expected ']' or ','") end
  end
  return res, i
end


local function parse_object(str, i)
  local res = {}
  i = i + 1
  while 1 do
    local key, val
    i = next_char(str, i, space_chars, true)
    -- Empty / end of object?
    if str:sub(i, i) == "}" then
      i = i + 1
      break
    end
    -- Read key
    if str:sub(i, i) ~= '"' then
      decode_error(str, i, "expected string for key")
    end
    key, i = parse(str, i)
    -- Read ':' delimiter
    i = next_char(str, i, space_chars, true)
    if str:sub(i, i) ~= ":" then
      decode_error(str, i, "expected ':' after key")
    end
    i = next_char(str, i + 1, space_chars, true)
    -- Read value
    val, i = parse(str, i)
    -- Set
    res[key] = val
    -- Next token
    i = next_char(str, i, space_chars, true)
    local chr = str:sub(i, i)
    i = i + 1
    if chr == "}" then break end
    if chr ~= "," then decode_error(str, i, "expected '}' or ','") end
  end
  return res, i
end


local char_func_map = {
  [ '"' ] = parse_string,
  [ "0" ] = parse_number,
  [ "1" ] = parse_number,
  [ "2" ] = parse_number,
  [ "3" ] = parse_number,
  [ "4" ] = parse_number,
  [ "5" ] = parse_number,
  [ "6" ] = parse_number,
  [ "7" ] = parse_number,
  [ "8" ] = parse_number,
  [ "9" ] = parse_number,
  [ "-" ] = parse_number,
  [ "t" ] = parse_literal,
  [ "f" ] = parse_literal,
  [ "n" ] = parse_literal,
  [ "[" ] = parse_array,
  [ "{" ] = parse_object,
}


parse = function(str, idx)
  local chr = str:sub(idx, idx)
  local f = char_func_map[chr]
  if f then
    return f(str, idx)
  end
  decode_error(str, idx, "unexpected character '" .. chr .. "'")
end


function json.decode(str)
  if type(str) ~= "string" then
    error("expected argument of type string, got " .. type(str))
  end
  local res, idx = parse(str, next_char(str, 1, space_chars, true))
  idx = next_char(str, idx, space_chars, true)
  if idx <= #str then
    decode_error(str, idx, "trailing garbage")
  end
  return res
end

-- End JSON library.


global({ common = {} })
common.fopen = system.fopen or io.open
common.file_rename = system.rename or os.rename
common.file_remove = system.remove or os.remove
function common.merge(dst, src) for k, v in pairs(src) do dst[k] = v end return dst end
function common.map(l, p) local t = {} for i, v in ipairs(l) do table.insert(t, p(v, i)) end return t end
function common.each(l, p) for i, v in ipairs(l) do p(v) end end
function common.flat_map(l, p) local t = {} for i, v in ipairs(l) do local r = p(v) for k, w in ipairs(r) do table.insert(t, w) end end return t end
function common.concat(...) local t = {} for i, tt in ipairs({ ... }) do for j, v in ipairs(tt) do table.insert(t, v) end end return t end
function common.grep(l, p) local t = {} for i, v in ipairs(l) do if p(v) then table.insert(t, v) end end return t end
function common.first(l, p) for i, v in ipairs(l) do if (type(p) == 'function' and p(v)) or p == v then return v end end end
function common.slice(t, i, l) local n = {} for j = i, l ~= nil and (i - l) or #t do table.insert(n, t[j]) end return n end
function common.join(j, l) local s = "" for i, v in ipairs(l) do if i > 1 then s = s .. j .. v else s = v end end return s end
function common.sort(t, f) table.sort(t, f) return t end
function common.write(path, contents)
  local f = assert(common.fopen(path, "wb"))
  local ok, err = f:write(contents)
  local closed, close_error = f:close()
  assert(ok and closed, err or close_error)
end
function common.read(path) local f, err = common.fopen(path, "rb") if not f then error("can't read from " .. path .. ": " .. err) end local str = f:read("*all") f:close() return str end
function common.uniq(l) local t = {} local k = {} for i,v in ipairs(l) do if not k[v] then table.insert(t, v) k[v] = true end end return t end
function common.delete(h, d) local t = {} for k,v in pairs(h) do if k ~= d then t[k] = v end end return t end
function common.intersection(a,b)
  if type(a) ~= 'table' then a = { a } end
  if type(b) ~= 'table' then b = { b } end
  return common.grep(a, function(ae) return #common.grep(b, function(be) return be == ae end) > 0 end)
end
function common.canonical_order(hash) local t = {} for k,v in pairs(hash) do table.insert(t, k) end table.sort(t) return t end
function common.split(splitter, str)
  local o = 1
  local res = {}
  while true do
      local s, e = str:find(splitter, o)
      table.insert(res, str:sub(o, s and (s - 1) or #str))
      if not s then break end
      o = e + 1
  end
  return table.unpack(res)
end

function common.handleize(str) return str:lower():gsub("[^a-z0-9%-_]+", "-"):gsub("%-+", "-"):gsub("^%-+", ""):gsub("%-+$", "") end
function common.is_commit_hash(hash) return #hash == 40 and not hash:find("[^a-f0-9]") end
function common.dirname(path) local s = path:reverse():find("[/\\]") if not s then return path end return path:sub(1, #path - s) end
function common.basename(path) local s = path:reverse():find("[/\\]") if not s then return path end return path:sub(#path - s + 2) end
function common.exists(path) return path and system.stat(path) and path end
function common.path(exec)
  -- On windows, in theory to resolve things, we also check the working directory even without a PATHSEP.
  if exec:find(PATHSEP) or PLATFORM == "windows" and system.stat(exec) then return exec end
  return common.first(common.map({ common.split(":", os.getenv("PATH")) }, function(e) return e .. PATHSEP .. exec end), function(e) local s = system.stat(e) return s and s.type ~= "dir" and s.mode and s.mode & 73 and (not s.symlink or system.stat(s.symlink)) end)
end
function common.normalize_path(path) if PLATFORM == "windows" and path then path = path:gsub("/", PATHSEP) end if not path or not path:find("^~") then return path end return os.getenv("HOME") .. path:sub(2) end
function common.rmrf(root)
  local info = root and root ~= "" and system.stat(root)
  if not info then return end
  if info.type == "file" or info.symlink then
    if PLATFORM == "windows" and info.symlink and info.type == "dir" then
      system.rmdir(root)
    else
      local status, err = common.file_remove(root)
      if not status then
        if not err:find("denied") then error("can't remove " .. root .. ": " .. err) end
        system.chmod(root, 448) -- chmod so that we can write, for windows.
        status, err = common.file_remove(root)
        if not status then error("can't remove " .. root .. ": " .. err) end
      end
    end
  else
    for i,v in ipairs(system.ls(root)) do common.rmrf(root .. PATHSEP .. v) end
    system.rmdir(root)
  end
end
function common.mkdirp(path)
  local stat = system.stat(path)
  if stat and stat.type == "dir" then return true end
  if stat and stat.type == "file" then error("path " .. path .. " exists") end
  local segments = { common.split("[/\\]", path) }
  local target
  local extant_root = 0
  for i, dirname in ipairs(segments) do -- we need to do this, incase directories earlier in the chain exist, but we don't have permission to read.
    target = target and target .. PATHSEP .. dirname or dirname
    if system.stat(target) then extant_root = i end
  end
  target = nil
  for i, dirname in ipairs(segments) do
    target = target and target .. PATHSEP .. dirname or dirname
    if i >= extant_root and target ~= "" and not target:find("^[A-Z]:$") and not system.stat(target) then system.mkdir(target) end
  end
end
local DID_WARN_SYMLINK = false

function common.symlink(src, dst)
  local status, result = pcall(system.symlink, src, dst)
  if status then return result end
  if PLATFORM == "windows" then
    if not DID_WARN_SYMLINK then
      log.warning("Error creating symlink at " .. dst .. ", falling back to copying: " .. result)
      DID_WARN_SYMLINK = true
    end
    return common.copy(src, dst, true)
  end
  error(result)
end

function common.copy(src, dst, hidden, symlink)
  local src_stat, err = system.stat(src)
  if not src_stat then error("can't stat " .. src .. ": " .. tostring(err)) end
  if not hidden and common.basename(src):find("^%.") then return end
  local dst_stat = system.stat(dst)
  if dst_stat and dst_stat.type == "dir" then return common.copy(src, dst .. PATHSEP .. common.basename(src), hidden, symlink) end
  if src_stat.type == "dir" then
    common.mkdirp(dst)
    for i, file in ipairs(system.ls(src)) do common.copy(src .. PATHSEP .. file, dst .. PATHSEP .. file, hidden, symlink) end
  elseif not symlink then
    local src_io, err1 = common.fopen(src, "rb")
    if err1 then error("can't open for reading " .. src .. ": " .. err1) end
    local dst_io, err2 = common.fopen(dst, "wb")
    if err2 then error("can't open for writing " .. dst .. ": " .. err2) end
    while true do
      local chunk = src_io:read(64*1024)
      if not chunk then break end
      dst_io:write(chunk)
    end
    dst_io:close()
    src_io:close()
    system.chmod(dst, src_stat.mode)
  else
    common.symlink(src, dst)
  end
end
function common.rename(src, dst)
  if not common.file_rename(src, dst) then
    common.copy(src, dst)
    common.rmrf(src)
  end
end
function common.reset(path, ref, type)
  if common.is_commit_hash(ref) then
    system.reset(path, ref, type)
  else
    if not pcall(system.reset, path, "refs/tags/" .. ref, type) then system.reset(path, "refs/remotes/origin/" .. ref, type) end
  end
end
function common.chdir(dir, callback)
  local wd = system.pwd()
  system.chdir(dir)
  local status, err = pcall(callback)
  system.chdir(wd)
  if not status then error(err, 0) end
end
function common.stat(path)
  local stat = system.stat(path)
  if not stat then error("can't find file or directory at " .. path) end
  return stat
end

function common.args(arguments, options)
  local args = {}
  local i = 1
  for k,v in pairs(arguments) do if math.type(k) ~= "integer" then args[k] = v end end
  while i <= #arguments do
    local s,e, option, value = arguments[i]:find("%-%-([^=]+)=?(.*)")
    local option_name = s and (options[option] and option or option:gsub("^no%-", ""))
    if options[option_name] then
      local flag_type = options[option_name]
      if flag_type == "flag" then
        args[option] = (option_name == option or not option:find("^no-")) and true or false
      elseif flag_type == "string" or flag_type == "number" or flag_type == "array" then
        if not value or value == "" then
          if i == #arguments then error("option " .. option .. " requires a " .. flag_type) end
          value = arguments[i+1]
          i = i + 1
        end
        if flag_type == "number" and tonumber(flag_type) == nil then error("option " .. option .. " should be a number") end
        if flag_type == "array" then
          args[option] = args[option] or {}
          table.insert(args[option], value)
        else
          args[option] = value
        end
      end
    else
      table.insert(args, arguments[i])
    end
    i = i + 1
  end
  return args
end

local function get_executable_extension(arch)
  return arch:find("windows") and ".exe" or ""
end

global({
  LATEST_MOD_VERSION = "3.11.0",
  EXECUTABLE_EXTENSION = PLATFORM == "windows" and ".exe" or "",
  SHOULD_COLOR = ((PLATFORM == "windows" or (os.getenv("TERM") and os.getenv("TERM") ~= "dumb")) and not os.getenv("NO_COLOR")) or false
})
global({
  "HOME", "USERDIR", "CACHEDIR", "CONFIGDIR", "BOTTLEDIR", "JSON", "TABLE", "HEADER", "RAW", "VERBOSE", "FILTRATION", "UPDATE", "MOD_VERSION", "QUIET", "FORCE", "REINSTALL", "CONFIG",
  "NO_COLOR", "AUTO_PULL_REMOTES", "ARCH", "ASSUME_YES", "NO_INSTALL_OPTIONAL", "TMPDIR", "DATADIR", "BINARY", "POST", "PROGRESS", "SYMLINK", "REPOSITORY", "EPHEMERAL",
  "MASK", "settings", "repositories", "pragticals", "system_bottle", "primary_pragtical", "progress_bar_label", "write_progress_bar"
})
global({ Addon = {}, Repository = {}, Pragtical = {}, Bottle = {}, ppm = {}, log = {} })

-- in the cases where we don't have a manifest, assume generalized structure, take addons folder, trawl through it, build manifest that way
-- assuming each .lua file under the `addons` folder is a addon. also parse the README, if present, and see if any of the addons
-- Ignore any requries that are in CORE_PLUGINS.
local CORE_PLUGINS = {
  autocomplete = true, autoreload = true, contextmenu = true, detectindent = true, drawwhitespace = true, language_c = true, language_cpp = true, language_css = true, language_dart = true,
  language_html = true, language_js = true, language_lua = true, language_md = true, language_python = true, language_xml = true, lineguide = true, linewrapping = true, macro = true,
  projectsearch = true, quote = true, reflow = true, scale = true, tabularize = true, toolbarview = true, treeview = true, trimwhitespace = true, workspace = true
}

local function engage_locks(func, err, warn)
  if not system.stat(CACHEDIR) then common.mkdirp(CACHEDIR) end
  local lockfile = CACHEDIR .. PATHSEP .. ".lock"
  if not system.stat(lockfile) then common.write(lockfile, "") end
  return system.flock(lockfile, func, err, warn)
end

local colors = {
  red = 31,
  green = 32,
  yellow = 33,
  blue = 34,
  cyan = 36
}
local function colorize(text, color)
  if not SHOULD_COLOR or not TTY or NO_COLOR or not color then return text end
  return "\x1B[" .. colors[color] .. "m" .. text .. "\x1B[0m"
end

local actions, warnings = {}, {}
function log.action(message, color)
  if JSON then table.insert(actions, message) end
  if not QUIET then
    io.stderr:write(colorize(message .. "\n", color))
    io.stderr:flush()
  end
end
function log.warning(message)
  if JSON then table.insert(warnings, message) end
  if not QUIET then
    io.stderr:write(colorize("warning: " .. message .. "\n", "yellow"))
    io.stderr:flush()
  end
end
local function assert_warning(condition, message) if not condition then log.warning(message) end end
function log.fatal_warning(message)
  if not FORCE then error(message .. "; use --force to override") else log.warning(message) end
end
function log.progress_action(message)
  if write_progress_bar then
    progress_bar_label = message
    if JSON and PROGRESS then
      io.stdout:write(json.encode({ progress = { label = progress_bar_label } }) .. "\n")
      io.stdout:flush()
    end
  else
    log.action(message)
  end
end
local function prompt(message)
  while true do
    system.tcflush(0)
    if not ASSUME_YES or not JSON then
      io.stderr:write(colorize(message .. " [Y/n]: ", "cyan"))
      if ASSUME_YES then io.stderr:write("Y\n") end
      io.stderr:flush()
    end
    if ASSUME_YES then return true end
    local response = io.stdin:read("*line")
    if (response == "" or response:lower() == "y" or response:lower() == "n") then
      return not response:find("%S") or response:find("^%s*[yY]%s*$")
    end
  end
end


function common.request(method, source, options)
  assert(not NO_NETWORK, "aborting networking action")
  options = options or {}
  if not options.depth then options.depth = {} end
  table.insert(options.depth, source)
  local target, checksum, callback, depth = options.target, options.checksum or "SKIP", options.callback, options.depth
  if not source then error("requires url") end
  if #depth > 10 then error("too many redirects") end
  if VERBOSE then log.action(method .. "ing " .. source .. "...") end
  local _, _, protocol, hostname, port, rest = source:find("^(https?)://([^:/?]+):?(%d*)(.*)$")
  if #depth == 1 then log.progress_action("Downloading " .. options.depth[1]:sub(1, 100) .. "...") end
  if not protocol then error("malfomed url " .. source) end
  if not port or port == "" then port = protocol == "https" and 443 or 80 end
  if not rest or rest == "" then rest = "/" end
  local res, headers
  local proxy_host, proxy_port = (os.getenv(protocol:upper() .. "_PROXY") or ""):gsub("^https?://", ""):match("^([^:]+):?(.*)$")
  if checksum == "SKIP" and not target then
    res, headers = system.request(method, protocol, hostname, port, rest, target, callback, proxy_host, proxy_port)
    if headers.location then return common.request(method, headers.location, common.merge(options, { })) end
    return res, headers
  end
  local cache_dir = checksum == "SKIP" and TMPDIR or (options.cache or CACHEDIR)
  if not system.stat(cache_dir .. PATHSEP .. "files") then common.mkdirp(cache_dir .. PATHSEP .. "files") end
  local cache_path = cache_dir .. PATHSEP .. "files" .. PATHSEP .. system.hash(checksum .. options.depth[1])
  if checksum ~= "SKIP" and system.stat(cache_path) and system.hash(cache_path, "file") ~= checksum then common.rmrf(cache_path) end
  if not system.stat(cache_path) then
    res, headers = system.request(method, protocol, hostname, port, rest, cache_path .. ".part", callback, proxy_host, proxy_port)
    if headers.location then return common.request(method, headers.location, common.merge(options, {  })) end
    if checksum ~= "SKIP" and system.hash(cache_path .. ".part", "file") ~= checksum then
      common.rmrf(cache_path .. ".part")
      log.fatal_warning("checksum doesn't match for " .. options.depth[1])
    end
    common.rename(cache_path .. ".part", cache_path)
  end
  if target then common.copy(cache_path, target) else res = common.fopen(cache_path, "rb"):read("*all") end
  if checksum == "SKIP" then common.rmrf(cache_path) end
  return res, headers
end
function common.get(source, options) return common.request("GET", source, options) end
function common.head(source, options) return select(2, common.request("HEAD", source, options)) end


-- Determines whether two addons located at different paths are actually different based on their contents.
-- If path1 is a directory, allow extra files in path2 (such as binary downloads).
function common.is_path_different(path1, path2, bundled)
  local stat1, stat2 = system.stat(path1), system.stat(path2)
  if not stat1 or not stat2 or stat1.type ~= stat2.type then return true end
  if stat1.type == "dir" then
    for i, file in ipairs(system.ls(path1)) do
      if not common.basename(file):find("^%.") and common.is_path_different(path1 .. PATHSEP .. file, path2 .. PATHSEP.. file, bundled) then return true end
    end
    return false
  end
  -- Bundled Lua can come from a checkout with different line endings.
  if bundled and path1:match("%.lua$") and path2:match("%.lua$") then
    local a, b = common.read(path1), common.read(path2)
    if a == b then return false end
    if a:find("%z") or b:find("%z") then return true end
    return a:gsub("\r\n", "\n") ~= b:gsub("\r\n", "\n")
  end
  return system.hash(path1, "file") ~= system.hash(path2, "file")
end



local function compare_version(a, b) -- compares semver
  if not a or not b then return false end
  local _, _, majora, minora, revisiona = tostring(a):find("(%d+)%.?(%d*)%.?(%d*)")
  local _, _, majorb, minorb, revisionb = tostring(b):find("(%d+)%.?(%d*)%.?(%d*)")
  if majora == nil then error("can't parse version " .. a) end
  if majorb == nil then error("can't parse version " .. b) end
  majora, minora, revisiona = tonumber(majora) or 0, tonumber(minora) or 0, tonumber(revisiona) or 0
  majorb, minorb, revisionb = tonumber(majorb) or 0, tonumber(minorb) or 0, tonumber(revisionb) or 0
  if majora ~= majorb then return majora < majorb and -3 or 3 end
  if minora ~= minorb then return minora < minorb and -2 or 2 end
  if revisiona ~= revisionb then return revisiona < revisionb and -1 or 1 end
  return 0
end

local function match_version(version, pattern)
  if not pattern then return true end
  if not version then return false end
  if pattern:find("^>=") then return compare_version(version, pattern:sub(3)) >= 0 end
  if pattern:find("^<=") then return compare_version(version, pattern:sub(3)) <= 0 end
  if pattern:find("^<") then return compare_version(version, pattern:sub(2)) == -1 end
  if pattern:find("^>") then return compare_version(version, pattern:sub(2)) == 1 end
  if pattern:find("^=") then return compare_version(version, pattern:sub(2)) == 0 end
  return version == pattern
end

local function compatible_modversion(pragtical_modversion, addon_modversion)
  local result = compare_version(pragtical_modversion, addon_modversion)
  return result >= 0 and result < 3
end

local installations = { records = {}, cache = {}, histories = {}, wanted = {}, replacements = {} }

-- During staging the resolver sees live addons overlaid with this batch's changes.
local stage
local folders = { plugins = true, colors = true, fonts = true, libraries = true }

-- Include hidden files and directory membership: a later local addition must
-- invalidate replacement of the whole addon just as a changed file would.
local function digest(path, depth, check_locks)
  local info, err = system.stat(path)
  if not info then
    -- Only a missing addon root means "not installed". A child we just
    -- enumerated must be readable or the whole snapshot is invalid.
    if PLATFORM == "windows" and depth and depth > 0 then
      error({ code = "file_unavailable", message = "Cannot verify " .. path .. ": " .. tostring(err) }, 0)
    end
    return false
  end
  assert(not info.symlink and (depth or 0) < 64, "cannot stage linked or deeply nested target: " .. path)
  if check_locks and system.check_removable then system.check_removable(path) end
  if info.type == "file" then return system.hash(path, "file") end
  assert(info.type == "dir", "unsupported addon path: " .. path)
  local files = system.ls(path)
  table.sort(files)
  for i, name in ipairs(files) do
    files[i] = name .. "\0" .. digest(path .. "/" .. name, (depth or 0) + 1, check_locks)
  end
  return system.hash("dir\0" .. table.concat(files, "\0"))
end

local function relative_addon(path)
  local prefix = USERDIR .. PATHSEP
  assert(path:sub(1, #prefix) == prefix, "target outside user profile: " .. path)
  local rel = path:sub(#prefix + 1):gsub("\\", "/")
  local folder, name = rel:match("^([^/]+)/([^/]+)$")
  assert(folders[folder] and name:match("^[%w_ .%-]+$") and not name:match("^%.")
    and not name:match("[%. ]$"), "invalid addon target: " .. path)
  assert(not (folder == "plugins" and name:lower() == "plugin_manager")
    and not (folder == "plugins" and name:lower() == "plugin_manager.lua"), "Plugin Manager cannot replace itself")
  return rel
end

local function mark_target(rel, id)
  if not stage.targets[rel] then
    stage.targets[rel] = { id = id, before = digest(USERDIR .. "/" .. rel) }
  end
  stage.targets[rel].slot = stage.write_slots[rel] or "a"
  stage.changed[rel] = true
  if stage.request.action == "upgrade" and stage.targets[rel].before then
    stage.request.upgrades[id] = true
  end
end

local function overlay(path)
  if stage then
    local rel = path:sub(#USERDIR + 2):gsub("\\", "/")
    if stage.targets[rel] then return stage.dir .. "/" .. stage.targets[rel].slot .. "/" .. rel end
  end
  return path
end

local function addon_names(path, user)
  local names = system.stat(path) and system.ls(path) or {}
  if stage and user then
    local prefix = common.basename(path) .. "/"
    local seen = {}
    for _, name in ipairs(names) do seen[name] = true end
    for rel, target in pairs(stage.targets) do
      if rel:sub(1, #prefix) == prefix then
        seen[rel:sub(#prefix + 1)] = system.stat(stage.dir .. "/" .. target.slot .. "/" .. rel) ~= nil or nil
      end
    end
    names = common.canonical_order(seen)
  end
  return names
end

function installations.key(path)
  local stat = system.stat(path)
  if stat then path = stat.abs_path
  elseif not path:find("^[/\\]") and not path:find("^%a:") then path = system.pwd() .. PATHSEP .. path end
  path = path:gsub("\\", "/"):gsub("/+$", "")
  local parts = {}
  for part in path:gmatch("[^/]+") do
    if part == ".." then table.remove(parts)
    elseif part ~= "." then parts[#parts + 1] = part end
  end
  path = (path:sub(1, 1) == "/" and "/" or "") .. table.concat(parts, "/")
  return PLATFORM == "windows" and path:lower() or path
end

function installations.valid_files(files)
  if type(files) ~= "table" or not next(files) then return false end
  for name, hash in pairs(files) do
    if type(name) ~= "string" or name:find("\\", 1, true) or name:find("^[/\\]") or name:find(":") or
      ("/" .. name .. "/"):find("/%.%./") or type(hash) ~= "string" or
      #hash ~= 64 or hash:find("[^a-f0-9]") then return false end
  end
  return true
end

function installations.valid_record(record)
  return type(record) == "table" and type(record.id) == "string" and
    type(record.type) == "string" and type(record.version) == "string" and
    record.version:find("^%d+[%w%.%-_]*$") and type(record.repository) == "string" and
    type(record.metadata) == "table" and record.metadata.id == record.id and
    (record.metadata.type or "plugin") == record.type and record.metadata.version == record.version and
    (record.metadata.dependencies == nil or type(record.metadata.dependencies) == "table") and
    (record.metadata.tags == nil or type(record.metadata.tags) == "table") and
    installations.valid_files(record.files) and (record.payload == nil or installations.valid_files(record.payload))
end

function installations.atomic_write(path, contents)
  common.mkdirp(common.dirname(path))
  local temporary = path .. ".part"
  common.write(temporary, contents)
  local ok, err = pcall(system.replace_file, temporary, path)
  if not ok then common.file_remove(temporary); error(err, 0) end
end

function installations.load()
  installations.records, installations.histories, installations.wanted = {}, {}, {}
  installations.cache, installations.replacements, installations.readonly = {}, {}, false
  local path = CONFIGDIR .. PATHSEP .. "installations.json"
  local function read(name)
    if not system.stat(name) then return end
    local ok, data = pcall(function() return json.decode(common.read(name)) end)
    if ok and type(data) == "table" and data.schema_version == 1 and type(data.installations) == "table" then return data end
  end
  local data = read(path)
  if not data and system.stat(path) then
    log.warning("invalid installation ledger; recovering verified records only")
    data = read(path .. ".bak")
    if not data then installations.readonly = true end
  end
  if data then
    for key, record in pairs(data.installations) do
      if type(key) == "string" and installations.valid_record(record) then
        installations.records[key] = record
      else log.warning("ignoring invalid installation record") end
    end
  end
  local cache_path = CACHEDIR .. PATHSEP .. "installation-recovery.json"
  if system.stat(cache_path) then
    local ok, cached = pcall(function() return json.decode(common.read(cache_path)) end)
    if ok and type(cached) == "table" and cached.schema_version == 1 and type(cached.entries) == "table" then
      installations.cache = cached.entries
    end
  end
end

function installations.save()
  if installations.readonly then error("installation ledger is invalid; restore or remove it before changing plugins") end
  if stage then stage.save_records = true; return end
  local path = CONFIGDIR .. PATHSEP .. "installations.json"
  if system.stat(path) then
    local ok, previous = pcall(function()
      local contents = common.read(path)
      local data = json.decode(contents)
      return type(data) == "table" and data.schema_version == 1 and contents or nil
    end)
    if ok and previous then installations.atomic_write(path .. ".bak", previous) end
  end
  installations.atomic_write(path, json.encode({ schema_version = 1, installations = installations.records }))
end

function installations.files(path, prefix, result, depth)
  local stat = system.stat(path)
  if not stat or (depth or 0) > 64 then error("cannot fingerprint installed path " .. path) end
  result, prefix = result or {}, prefix or ""
  if stat.type == "file" then result[prefix] = system.hash(path, "file")
  elseif stat.type == "dir" then
    for _, file in ipairs(system.ls(path)) do
      if file:sub(1, 1) ~= "." then
        installations.files(path .. PATHSEP .. file, prefix .. (prefix ~= "" and "/" or "") .. file, result, (depth or 0) + 1)
      end
    end
  else error("unsupported installed path " .. path) end
  return result
end

function installations.matches(files, path)
  if not installations.valid_files(files) then return false end
  for name, hash in pairs(files) do
    local file = path .. (name ~= "" and (PATHSEP .. name:gsub("/", PATHSEP)) or "")
    local stat = system.stat(file)
    if not stat or stat.type ~= "file" then return false end
    local ok, actual = pcall(system.hash, file, "file")
    if not ok or actual ~= hash then return false end
  end
  return true
end

function installations.fingerprint(files)
  local entries = {}
  for _, name in ipairs(common.canonical_order(files)) do entries[#entries + 1] = name .. "\0" .. files[name] end
  return system.hash(table.concat(entries, "\0"))
end

local installation_metadata = { "id", "type", "version", "mod_version", "dependencies", "conflicts", "replaces", "provides",
  "path", "organization", "files", "url", "checksum", "arch", "tags", "name", "description", "extra", "post" }

function installations.signature(value)
  if type(value) ~= "table" then return json.encode(value) end
  local entries = {}
  for _, key in ipairs(common.canonical_order(value)) do
    entries[#entries + 1] = json.encode(key) .. ":" .. installations.signature(value[key])
  end
  return "{" .. table.concat(entries, ",") .. "}"
end

function installations.recipe(addon)
  local recipe = {}
  for _, name in ipairs({ "dependencies", "conflicts", "path", "organization", "url", "checksum", "mod_version", "post" }) do
    recipe[name] = addon[name]
  end
  recipe.files = common.grep(addon.files or {}, function(file) return not file.optional and Addon.file_applies_to_arch(addon, file) end)
  return installations.signature(recipe)
end

function installations.version(addon) return addon.available_version or addon.version end

function installations.record(addon, files, commit)
  local metadata = {}
  for _, name in ipairs(installation_metadata) do metadata[name] = addon[name] end
  metadata.version = installations.version(addon)
  return {
    id = addon.id, type = addon.type, version = metadata.version,
    repository = addon.catalog_repository or addon.repository:url(), source_repository = addon.repository:url(),
    commit = commit, metadata = json.decode(json.encode(metadata)), files = files, payload = files,
    recipe = installations.recipe(addon)
  }
end

function installations.source_matches(record, addon)
  return record.repository == (addon.catalog_repository or addon.repository:url()) or
    record.source_repository == addon.repository:url()
end

-- A legacy copy is adoptable only when all required payloads are available offline.
function installations.expected(addon, commit)
  local expected = {}
  if addon.url then
    local cache = addon:get_cached_file_path(addon)
    if not cache then return end
    expected[addon.organization == "singleton" and "" or "init.lua"] = system.hash(cache, "file")
  elseif addon.path then
    local files
    if commit then files = system.git_read(addon.repository.local_path, commit, addon.path:gsub("\\", "/"), "hashes")
    elseif addon.local_path and system.stat(addon.local_path) then files = installations.files(addon.local_path) end
    if not files then return end
    if files[""] and addon.organization == "complex" then files["init.lua"], files[""] = files[""], nil end
    common.merge(expected, files)
  end
  for _, file in ipairs(addon.files or {}) do
    if addon:file_applies_to_arch(file) and not file.optional then
      local cache = addon:get_cached_file_path(file)
      if not cache then return end
      local name = file.path or common.basename(file.url)
      if name:find("%.zip$") or name:find("%.tar%.gz$") or name:find("%.tgz$") or name:find("%.gz$") then
        local temporary = TMPDIR .. PATHSEP .. "identify" .. PATHSEP .. system.hash(cache .. name)
        common.rmrf(temporary)
        common.mkdirp(temporary)
        local archive = name:find("%.zip$") or name:find("%.tar%.gz$") or name:find("%.tgz$")
        local target = archive and temporary or (temporary .. PATHSEP .. "payload")
        local ok, files = pcall(function()
          system.extract(cache, target)
          return installations.files(target)
        end)
        common.rmrf(temporary)
        if not ok then return end
        if archive then common.merge(expected, files)
        else expected[name:gsub("%.gz$", ""):gsub("\\", "/")] = files[""] end
      else expected[name:gsub("\\", "/")] = system.hash(cache, "file") end
    end
  end
  return installations.valid_files(expected) and expected or nil
end

function installations.history(repo)
  if installations.histories[repo.local_path] then return installations.histories[repo.local_path] end
  local history, previous, entries = {}, nil, {}
  local ok, complete = pcall(system.git_history, repo.local_path, function(commit)
    local oid = system.git_read(repo.local_path, commit, "manifest.json", "oid")
    if oid ~= previous then
      previous, entries = oid, {}
      local contents = oid and system.git_read(repo.local_path, commit, "manifest.json")
      local valid, manifest = pcall(json.decode, contents or "")
      if valid and type(manifest) == "table" then
        for _, metadata in ipairs(manifest.addons or manifest.plugins or {}) do
          if installations.wanted[metadata.id] and not metadata.remote then entries[#entries + 1] = metadata end
        end
      end
    end
    history[#history + 1] = { commit = commit, entries = entries }
    return true
  end)
  if not ok or not complete then history = {} end
  installations.histories[repo.local_path] = history
  return history
end

function installations.recover(path, candidates, previous)
  local found, ambiguous
  local function accept(record)
    if found and (found.version ~= record.version or found.repository ~= record.repository) then ambiguous = true end
    found = found or record
  end
  for _, addon in ipairs(candidates) do
    if not previous or installations.source_matches(previous, addon) then
      local ok, files = pcall(installations.expected, addon)
      if ok and files and installations.matches(files, path) then accept(installations.record(addon, files)) end
    end
  end
  if found then return not ambiguous and found or nil end
  local ok, actual = pcall(installations.files, path)
  if not ok then return end
  local visited = {}
  for _, candidate in ipairs(candidates) do
    local repo = candidate.repository
    if (not previous or installations.source_matches(previous, candidate)) and not visited[repo.local_path] then
      visited[repo.local_path] = true
      local readable, head = pcall(system.git_read, repo.local_path, "HEAD", ".", "commit")
      if not readable then head = nil end
      if head then
        local key = system.hash(repo.local_path .. head .. candidate.type .. candidate.id .. installations.fingerprint(actual) .. (previous and previous.repository or ""))
        local cached = installations.cache[key]
        if cached ~= nil then
          if installations.valid_record(cached) and cached.id == candidate.id and cached.type == candidate.type and
            installations.source_matches(cached, candidate) and installations.matches(cached.files, path) then accept(cached) end
        else
          log.progress_action("Identifying installed " .. candidate.id .. " from cached history...")
          local match, conflict, seen = nil, false, {}
          for _, snapshot in ipairs(installations.history(repo)) do
            for _, metadata in ipairs(snapshot.entries) do
              if metadata.id == candidate.id and (metadata.type or "plugin") == candidate.type and metadata.version then
                local source_path = (metadata.path or "."):gsub("\\", "/")
                local oid = system.git_read(repo.local_path, snapshot.commit, source_path, "oid")
                local identity = json.encode(metadata) .. tostring(oid)
                if not seen[identity] then
                  seen[identity] = true
                  local historical = Addon.new(repo, common.merge({}, metadata))
                  if not metadata.organization then
                    historical.organization = metadata.files and #metadata.files > 0 and "complex" or
                      (source_path:find("%.lua$") and "singleton" or "complex")
                  end
                  historical.catalog_repository = candidate.catalog_repository
                  local valid, files = pcall(installations.expected, historical, snapshot.commit)
                  if valid and files and installations.matches(files, path) then
                    local record = installations.record(historical, files, snapshot.commit)
                    if match and match.version ~= record.version then conflict = true end
                    match = match or record
                  end
                end
              end
            end
          end
          installations.cache[key] = not conflict and match or false
          if match and not conflict then accept(match) end
        end
      end
    end
  end
  local count = 0
  for _ in pairs(installations.cache) do count = count + 1 end
  if count > 1024 then installations.cache = {} end
  pcall(installations.atomic_write, CACHEDIR .. PATHSEP .. "installation-recovery.json",
    json.encode({ schema_version = 1, entries = installations.cache }))
  return not ambiguous and found or nil
end

function installations.inspect(path, candidates, bottle, live_path)
  local staged = path ~= live_path
  local key = installations.key(live_path)
  local records = bottle.pending_installations or installations.records
  if bottle.pending_installations then
    local root = bottle.local_path .. PATHSEP .. "user" .. PATHSEP
    key = installations.key(bottle.installation_root .. PATHSEP .. path:sub(#root + 1))
  end
  local record = records[key]
  if record and (record.id ~= candidates.id or record.type ~= candidates.type) then record = nil end
  -- Published payloads are immutable. Apply verifies their digest before moving them.
  local clean = record and (staged or installations.matches(record.files, path))
  if not clean then
    local recovered = installations.recover(path, candidates, record)
    if recovered then
      record, clean = recovered, true
      records[key] = record
      if not bottle.pending_installations and not installations.readonly then installations.save() end
    end
  end
  local latest, source_exists
  for _, candidate in ipairs(candidates) do
    if not record or installations.source_matches(record, candidate) then
      source_exists = true
      if bottle.pragtical:is_compatible(candidate) and
        (not latest or compare_version(installations.version(latest), installations.version(candidate)) < 0) then latest = candidate end
    end
  end
  local state = { record = record, candidate = latest, protected = not clean or not source_exists, status = "orphan", path = path }
  if record then
    if source_exists then
      if not clean then state.status = "modified"
      elseif not latest then state.status = "installed"
      elseif compare_version(record.version, installations.version(latest)) < 0 then state.status = "upgradable"
      elseif staged and stage.request.action ~= "upgrade" and not stage.requested[record.id] then state.status = "installed"
      else
        local ok, expected = pcall(installations.expected, latest)
        local payload_changed = ok and expected and (not installations.matches(expected, path) or
          (record.payload and installations.fingerprint(record.payload) ~= installations.fingerprint(expected)))
        local recipe_changed = record.recipe and record.recipe ~= installations.recipe(latest)
        state.status = compare_version(record.version, installations.version(latest)) == 0 and
          (payload_changed or recipe_changed) and "upgradable" or "installed"
      end
    end
  elseif #candidates > 0 then state.status = "local" end
  if latest and (state.status == "upgradable" or state.protected) then state.available_version = installations.version(latest) end
  return state
end

function installations.capture(addon, bottle, path)
  if addon.type == "meta" then return end
  local record = installations.record(addon, installations.files(path))
  local ok, payload = pcall(installations.expected, addon)
  record.payload = ok and payload or nil
  local target = stage and addon:get_install_path_at(USERDIR) or
    (bottle.installation_root and addon:get_install_path_at(bottle.installation_root) or path)
  if bottle.pending_installations then bottle.pending_installations[installations.key(target)] = record
  else installations.records[installations.key(target)] = record; installations.save() end
end

function installations.remove_tree(path)
  local prefix, changed = installations.key(path) .. "/", false
  for key in pairs(installations.records) do
    if key:sub(1, #prefix) == prefix then installations.records[key], changed = nil, true end
  end
  if changed then installations.save() end
end


-- There can exist many different versions of an addon. All statuses are relative to a particular pragtical bottle.
-- available: Addon is available in a repository, and can be installed. There is no comparable version on the system.
-- upgradable: Addon is installed, but does not match the highest version in any repository.
-- orphan: Addon is installed, but there is no corresponding addon in any repository.
-- installed: Addon is installed, and matches the highest version in any repository, or highest version is incompatible.
-- core: Addon is a part of the pragtical data directory, and doesn't have corresponding addons in any repository.
-- bundled: Addon is part of the pragtical data directory, but has corresponding addons in any repository.
-- incompatible: Addon is not installed and conflicts with existing installed addons.
function Addon.__index(self, idx) return rawget(self, idx) or Addon[idx] end
function Addon.new(repository, metadata)
  if type(metadata.id) ~= 'string' or metadata.id:find("[^a-z0-9%-_]") then error("addon requires a valid id " .. (metadata.id and "(" .. metadata.id .. " is invalid)" or "")) end
  local type = metadata.type or "plugin"
  if metadata.type ~= "meta" and not metadata.path and not metadata.files and not metadata.url and not metadata.remote then metadata.path = "." end
  if metadata.path then metadata.path = metadata.path:gsub("/", PATHSEP) end
  local self = setmetatable(common.merge({
    repository = repository,
    tags = {},
    type = type,
    path = nil,
    remote = nil,
    version = "1.0",
    location = "user",
    dependencies = {},
    conflicts = {},
    name = metadata.id
  }, metadata), Addon)
  self.type = type
  self.catalog_repository = repository and repository:url() or nil
  if metadata.unknown_version then self.version = nil end
  -- Directory.
  local plural_type = type == "library" and "libraries" or (type .. "s")
  if not self.path and repository and repository.local_path and system.stat(repository.local_path .. PATHSEP .. plural_type  .. PATHSEP .. self.id .. ".lua") then self.path = plural_type .. PATHSEP .. self.id .. ".lua" end
  if not self.path and repository and repository.local_path and system.stat(repository.local_path .. PATHSEP .. plural_type .. PATHSEP .. self.id) then self.path = plural_type .. PATHSEP .. self.id end

  if self.dependencies and #self.dependencies > 0 then
    local t = {}
    for i,v in ipairs(self.dependencies) do t[v] = {} end
    self.dependencies = t
  end
  if not self.local_path and repository then
    local path = (self.remote and Repository.url(self.remote) or repository).local_path
    if path and self.path and self.path ~= "." and self.path ~= "" then
      path = path .. PATHSEP .. self.path:gsub("^[/\\]+", "")
    end
    if path and (not self.remote or system.stat(path)) then self.local_path = path end
  end
  self.organization = metadata.organization or (((self.files and #self.files > 0) or (not self.url and (not self.path or not (self.local_path and (system.stat(self.local_path) or {}).type == "file")))) and "complex" or "singleton")
  return self
end

function Addon:get_unique_identifier()
  return self.id .. ":" .. (self.version or "") .. (self.mod_version and ("-" .. self.mod_version) or "")
end

function Addon:is_stub() return self.remote end
function Addon:is_asset() return self.type == "font" end

function Addon:unstub()
  if not self:is_stub() or self.inaccessible then return end
  local repo
  local status, err = pcall(function()
    local stub_version = self.version
    local catalog_repository = self.catalog_repository
    repo = Repository.url(self.remote):fetch_if_not_present()
    local manifest = repo:parse_manifest(self.id)
    local remote_entry = common.grep(manifest['addons'] or manifest['plugins'], function(e) return e.id == self.id end)[1]
    if not remote_entry then error("can't find " .. self.type .. " " .. self.id .. " on " .. self.remote) end
    local addon = Addon.new(repo, remote_entry)

    -- merge in attribtues that are probably more accurate than the stub
    if addon.version ~= self.version then log.warning(self.id .. " stub on " .. self.repository:url() .. " has differing version from remote (" .. self.version .. " vs " .. addon.version .. "); may lead to install being inconsistent") end
    -- if addon.mod_version ~= self.mod_version then log.warning(self.id .. " stub on " .. self.repository:url() .. " has differing mod_version from remote (" .. self.mod_version .. " vs " .. addon.mod_version .. ")") end
    for k,v in pairs(addon) do self[k] = v end
    self.catalog_repository = catalog_repository
    if repo.branch and stub_version and self.version and compare_version(self.version, stub_version) < 0 then
      self.available_version = stub_version
    end
  end)
  if not status then self.inaccessible = err end
  return repo
end

function Addon.is_addon_different(downloaded_path, installed_path, bundled)
  local is_downloaded_single = downloaded_path:find("%.lua$")
  local is_installed_single = installed_path:find("%.lua$")
  local target = is_downloaded_single and not is_installed_single and installed_path .. PATHSEP .. "init.lua" or installed_path
  return common.is_path_different(downloaded_path, target, bundled)
end

function Addon:file_applies_to_arch(file)
  if not file.arch then return true end
  local file_arch = type(file.arch) == "string" and { file.arch } or file.arch
  return #common.grep(file_arch, function(e) return e == "*" or #common.grep(ARCH, function(arch) return e == arch end) > 0 end) > 0
end

function Addon:get_cached_file_path(file)
  if not file.url or not file.checksum then return end
  local path = CACHEDIR .. PATHSEP .. "files" .. PATHSEP .. system.hash(file.checksum .. file.url)
  return system.stat(path) and path or nil
end

function Addon:files_match_install_path(install_path)
  if not self.files or #self.files == 0 then return nil end

  local matched = false
  for _, file in ipairs(self.files) do
    if self:file_applies_to_arch(file) and not file.optional then
      matched = true
      local cache_path = self:get_cached_file_path(file)
      if not cache_path then return nil end

      local name = file.path or common.basename(file.url)
      local basename = common.basename(name)
      local is_archive = basename:find("%.zip$") or basename:find("%.tar%.gz$") or basename:find("%.tgz$")
      if is_archive then
        local extracted_path = TMPDIR .. PATHSEP .. "compare" .. PATHSEP .. system.hash(cache_path .. install_path)
        common.rmrf(extracted_path)
        common.mkdirp(extracted_path)
        system.extract(cache_path, extracted_path)
        local is_different = common.is_path_different(extracted_path, install_path)
        common.rmrf(extracted_path)
        if is_different then return false end
      else
        local target = install_path .. PATHSEP .. name
        if basename:find("%.gz$") then
          target = install_path .. PATHSEP .. name:gsub("%.gz$", "")
        end
        if common.is_path_different(cache_path, target) then return false end
      end
    end
  end

  return matched and true or nil
end

function Addon:matches_install_path(install_path, bundled)
  local files_match = self:files_match_install_path(install_path)
  if files_match ~= nil then return files_match end
  return self.local_path and not Addon.is_addon_different(self.local_path, install_path, bundled)
end

function Addon:get_install_path_at(root)
  local folder = self.type == "library" and "libraries" or (self.type .. "s")
  local path = root .. PATHSEP .. folder
  if self:is_asset() and self.organization == "singleton" then
    if (self.path or self.url) and common.basename(self.path or self.url):gsub("%.%w+$", "") ~= self.id then
      log.warning(string.format("Mistmatch between asset url/path filename and id; (%s vs. %s)", self.path or self.url, self.id))
    end
    path = path .. PATHSEP .. (self.path and common.basename(self.path) or (self.url and common.basename(self.url) or self.id))
  else
    path = path .. PATHSEP .. self.id
    if self.organization == "singleton" then path = path .. ".lua" end
  end
  return path
end

function Addon:get_install_path(bottle)
  local root = ((self:is_core(bottle) or self:is_bundled()) and bottle.pragtical.datadir_path) or (bottle.local_path and (bottle.local_path .. PATHSEP .. "user") or USERDIR)
  local path = self:get_install_path_at(root)
  return root == USERDIR and overlay(path) or path
end

function Addon:get_bundled_path(bottle)
  return self:get_install_path_at(bottle.pragtical.datadir_path)
end

function Addon:is_orphan(bottle)
  if self.installation_state then return self.installation_state.status == "orphan" or self.installation_state.status == "local" end
  return not self.repository
end
function Addon:is_core(bottle) return self.location == "core" end
function Addon:is_bundled(bottle) return self.location == "bundled" end
function Addon:is_satisfied_by_bundled(bottle)
  if self:is_bundled(bottle) then return true end
  if not self.repository or not self.local_path then return false end
  if system.stat(self:get_install_path(bottle)) then return false end
  local bundled_path = self:get_bundled_path(bottle)
  return system.stat(bundled_path) and not Addon.is_addon_different(self.local_path, bundled_path, true)
end
function Addon:is_installed(bottle)
  if self:is_core(bottle) or self:is_bundled(bottle) or not self.repository then return true end
  if self.type == "meta" then
    if self:is_explicitly_installed(bottle) then return true end
    for k, v in pairs(self.dependencies) do
      if #common.grep({ bottle:get_addon(k) }, function(a) return a:is_installed(bottle) end) == 0 then
        return false
      end
    end
    return true
  end
  local install_path = self:get_install_path(bottle)
  if not system.stat(install_path) then return self:is_satisfied_by_bundled(bottle) end
  bottle:all_addons()
  local state = bottle.installation_states and bottle.installation_states[installations.key(install_path)]
  if state then
    return state.record ~= nil and not state.protected and state.status == "installed" and
      installations.source_matches(state.record, self) and state.record.version == installations.version(self)
  end
  return self:matches_install_path(install_path)
end
function Addon:is_upgradable(bottle)
  if self.installation_state then return self.installation_state.status == "upgradable" end
  if self:is_installed(bottle) then
    local addons = { bottle:get_addon(self.id) }
    for i, v in ipairs(addons) do
      if v.repository and self.version and v.version and v ~= self and compare_version(self.version, v.version) < 0 then
        return true
      end
    end
  end
  return false
end
function Addon:is_installable(bottle) return self.repository ~= nil and not self:is_core(bottle) end
function Addon:is_incompatible(addon)
  return (self.dependencies[addon.id] and not match_version(addon.version, self.dependencies[addon.id] and self.dependencies[addon.id].version)) or
    (self.conflicts[addon.id] and match_version(addon.version, self.conflicts[addon.id] and self.conflicts[addon.id].version))
end

function Addon:get_path(bottle)
  if self:is_satisfied_by_bundled(bottle) then return self:get_bundled_path(bottle) end
  return self:is_installed(bottle) and self:get_install_path(bottle) or self.local_path
end

function Addon:get_compatibilities(bottle)
  local dependency_list = common.canonical_order(self.dependencies)
  if #dependency_list == 0 then return {}, {} end
  local compatible_addons, incompatible_addons = {}, {}
  local installed_addons = bottle:installed_addons()
  for _, addon in ipairs(dependency_list) do
    local v = self.dependencies[addon]
    local potential_addons = { bottle:get_addon(addon, v.version, MOD_VERSION ~= "any" and { mod_version = bottle.pragtical.mod_version }) }
    for i, potential_addon in ipairs(potential_addons) do
      local incomaptibilities = common.grep(installed_addons, function(p) return p:is_incompatible(potential_addon) end)
      if #incomaptibilities == 0 then
        if not compatible_addons[addon] or
          potential_addon:is_installed(bottle) or
          (compare_version(compatible_addons[addon].version, potential_addon.version) and not compatible_addons[addon]:is_installed(bottle))
        then
          if not compatible_addons[addon] or not potential_addon:is_stub() then
            compatible_addons[addon] = potential_addon
          end
        end
      else
        incompatible_addons[addon] = incompatibilities
      end
    end
  end
  return compatible_addons, incompatible_addons
end



function Addon:install(bottle, installing)
  if MASK[self.id] then if not installing[self.id] then log.warning("won't install masked addon " .. self.id) end installing[self.id] = true return end
  if self:is_installed(bottle) and not REINSTALL then error("addon " .. self.id .. " is already installed") return end
  if self:is_stub() then self:unstub() end
  if self.inaccessible then error("addon " .. self.id .. " is inaccessible: " .. self.inaccessible) end
  local install_path = self:get_install_path(bottle)
  bottle:all_addons()
  local state = bottle.installation_states and bottle.installation_states[installations.key(install_path)]
  if state and state.protected and not installations.replacements[self.id] then
    error("can't replace protected " .. self.id .. "; explicitly reinstall it to replace local or modified files")
  end
  if installations.readonly then error("installation ledger is invalid; cannot safely change plugins") end
  local install_root = bottle.local_path and (bottle.local_path .. PATHSEP .. "user") or USERDIR
  local relative
  if stage and self.type ~= "meta" then
    assert(not self:is_core(bottle) and not self:is_bundled(), "cannot stage a bundled target")
    relative = relative_addon(self:get_install_path_at(USERDIR))
    install_root = stage.dir .. "/" .. (stage.write_slots[relative] or "a")
    install_path = install_root .. PATHSEP .. relative:gsub("/", PATHSEP)
  end
  if install_path:sub(1, #install_root + 1) ~= install_root .. PATHSEP then error("invalid install path: " .. install_path) end
  local temporary_install_path = install_path:sub(1, #TMPDIR + 1) == TMPDIR .. PATHSEP and install_path or
    (TMPDIR .. PATHSEP .. "install" .. PATHSEP .. system.hash(install_root) .. PATHSEP .. install_path:sub(#install_root + 2))

  local status, err = pcall(function()
    installing = installing or {}
    installing[self.id] = true
    local compatible, incompatible = self:get_compatibilities(bottle)
    local dependency_list = common.canonical_order(self.dependencies)
    for _, addon in ipairs(dependency_list) do
      if incompatible[addon] then error("can't install " .. self.id .. ": incompatible with " .. incompatible[addon][1].id .. ":" .. incompatible[addon][1].version) end
    end
    for _, addon in ipairs(dependency_list) do
      local v = self.dependencies[addon]
      if not compatible[addon] then
        if not v.optional then
          error("can't find dependency " .. addon .. (v.version and (":" .. v.version) or ""))
        else
          log.warning("can't find optional dependency " .. addon .. (v.version and (":" .. v.version) or ""))
        end
      end
    end
    for _, addon in ipairs(dependency_list) do
      local v = self.dependencies[addon]
      if compatible[addon] and not compatible[addon]:is_core(bottle) and not compatible[addon]:is_installed(bottle) then
        if not installing[addon] and (not v.optional or (not NO_INSTALL_OPTIONAL and prompt(addon .. " is an optional dependency of " .. self.id .. ". Should we install it?"))) then
          compatible[addon]:install(bottle, installing)
        end
      end
    end

    if self.type == "meta" then
      if stage then stage.meta[self.id] = { dependencies = self.dependencies } end
      log.action("Installed metapackage " .. self.id .. ".", "green")
      return
    end

    common.mkdirp(common.dirname(temporary_install_path))
    if self:is_upgradable(bottle) then
      log.action("Upgrading " .. self.organization .. " " .. self.type .. " " .. self.id .. ".", "green")
    else
      log.action("Installing " .. self.organization .. " " .. self.type .. " " .. self.id .. ".", "green")
    end
    if self.url then -- remote simple addon
      local path = temporary_install_path .. (self.organization == 'complex' and self.path and system.stat(self.local_path).type ~= "dir" and (PATHSEP .. "init.lua") or "")
      common.get(self.url, { target = path, checksum = self.checksum, callback = write_progress_bar })
      if VERBOSE then log.action("Downloaded file " .. self.url .. " to " .. path) end
    else -- local addon that has a local path
      local temporary_path = temporary_install_path .. (self.organization == 'complex' and self.path and system.stat(self.local_path).type ~= "dir" and (PATHSEP .. "init.lua") or "")
      if self.organization == 'complex' and self.path and common.stat(self.local_path).type ~= "dir" then common.mkdirp(temporary_install_path) end
      if self.path then
        local path = install_path .. (self.organization == 'complex' and self.path and common.stat(self.local_path).type ~= "dir" and (PATHSEP .. "init.lua") or "")
        if SYMLINK then
          if VERBOSE then log.action("Symlinking " .. self.local_path .. " to " .. path .. ".") end
        else
          if VERBOSE then log.action("Copying " .. self.local_path .. " to " .. path .. ".") end
        end
        common.copy(self.local_path, temporary_path, false, SYMLINK)
      end
    end


    local has_nonoptional_arched_files = #common.grep(self.files or {}, function(e) return e.arch and not e.optional end) > 0
    for _, arch in ipairs(ARCH) do
      local has_one_file = false
      for _, file in ipairs(self.files or {}) do
        local file_arch = file.arch and type(file.arch) == "string" and { file.arch } or file.arch
        if not file.arch or #common.grep(file_arch, function(e) return e == arch end) > 0 then
          if file.arch then has_one_file = true end
          if not file.optional or (not NO_INSTALL_OPTIONAL and prompt(common.basename(file.url) .. " is an optional file for " .. self.id .. ". Should we install it?")) then
            if not file.checksum then error("requires a checksum") end
            local target_path = install_path .. PATHSEP .. (file.path or common.basename(file.url))
            local temporary_path = temporary_install_path .. PATHSEP .. (file.path or common.basename(file.url))

            local local_path = self.repository.repo_path .. PATHSEP .. (file.path or common.basename(file.url))
            local stripped_local_path = local_path:find("%.[^%.]+%-[^%.]+%.[^%.]*$") and local_path:gsub("%.[^%.]+%-[^%.]+", "") or local_path

            if not system.stat(temporary_path) then
              common.mkdirp(common.dirname(temporary_path))
              if SYMLINK and self.repository:is_local() and system.stat(local_path) then
                log.action("Symlinking " .. local_path .. " to " .. target_path .. ".")
                common.symlink(local_path, temporary_path)
              elseif SYMLINK and self.repository:is_local() and system.stat(stripped_local_path) then
                log.action("Symlinking " .. stripped_local_path .. " to " .. target_path .. ".")
                common.symlink(stripped_local_path, temporary_path)
              else
                common.get(file.url, { target = temporary_path, checksum = file.checksum, callback = write_progress_bar })
                local basename = common.basename(target_path)
                local is_archive = basename:find("%.zip$") or basename:find("%.tar%.gz$") or basename:find("%.tgz$")
                local target = temporary_path
                if is_archive or basename:find("%.gz$") then
                  log.progress_action("Extracting " .. basename .. "...")
                  if VERBOSE then log.action("Extracting file " .. basename .. " in " .. install_path .. "...") end
                  target = temporary_install_path .. (not is_archive and (PATHSEP .. basename:gsub(".gz$", "")) or "")
                  system.extract(temporary_path, target)
                  common.file_remove(temporary_path)
                end
                if not is_archive and file.arch and file.arch ~= "*" then system.chmod(target, 448) end -- chmod any ARCH tagged file to rwx-------
              end
              if file.extra and file.extra.chmod_executable then
                for _, executable in ipairs(file.extra.chmod_executable) do
                  local path = common.dirname(temporary_path) .. PATHSEP .. executable:gsub("/", PATHSEP):gsub("^" .. PATHSEP, "")
                  if path:find(PATHSEP .. "%.%.") then error("invalid chmod_executable value " .. executable) end
                  local stat = system.stat(path)
                  if not stat then error("can't find executable to chmod_executable " .. path) end
                  if VERBOSE then log.action("Chmodding file " .. executable .. " to be executable.") end
                  system.chmod(path, stat.mode | 73)
                end
              end
            end
          end
        end
      end

      if has_nonoptional_arched_files and not has_one_file and (not self.arch or (self.arch ~= "*" and #common.grep(self.arch, function(a) return a == arch end) == 0)) then
        error("Addon " .. self.id .. " does not support arch " .. arch)
      end
    end
  end)
  bottle:invalidate_cache()
  if not status then
    common.rmrf(temporary_install_path)
    error(err, 0)
  elseif self.type ~= "meta" then
    if POST and self.post then
      common.chdir(temporary_install_path, function()
        for i, arch in ipairs(ARCH) do
          if type(self.post) == "table" and not self.post[ARCH] then error("can't find post command for arch " .. ARCH) end
          local code = os.system(type(self.post) == "table" and self.post[ARCH] or self.post) ~= 0
          if code ~= 0 then error("post step failed with error code " .. code) end
        end
      end)
    end
    if install_path ~= temporary_install_path then
      common.rmrf(install_path)
      common.mkdirp(common.dirname(install_path))
      common.rename(temporary_install_path, install_path)
    end
    if stage then mark_target(relative, self.id) end
    installations.capture(self, bottle, install_path)
  end
end

function Addon:depends_on(addon)
  if self.dependencies[addon.id] and self.dependencies[addon.id].optional ~= true then return true end
  for i,v in ipairs(addon.provides or {}) do if self.dependencies[v] and self.dependencies[v].optional ~= true then return true end end
  return false
end


function Addon:is_explicitly_installed(bottle)
  return common.first(settings.installed, function(id) return self.id == id end)
end


function Addon:get_orphaned_dependencies(bottle, uninstalling)
  local t = {}
  uninstalling = uninstalling or { [self.id] = true }
  local installed_addons = system_bottle:installed_addons()
  for i, id in ipairs(common.canonical_order(self.dependencies)) do
    local options = self.dependencies[id]
    local dependency = common.grep({ bottle:get_addon(id, options.version) }, function(e) return e.type == "meta" or e:is_installed(bottle) end)[1]
    if dependency then
      if  #common.grep(installed_addons, function(addon) return addon ~= self and addon:depends_on(dependency) and not uninstalling[addon.id] end) == 0
      and not ( dependency:is_explicitly_installed(bottle) or dependency:is_core(bottle) or dependency:is_satisfied_by_bundled(bottle) )
      and not (dependency.installation_state and dependency.installation_state.protected) then
        table.insert(t, dependency)
        uninstalling[dependency.id] = true
        t = common.concat(t, dependency:get_orphaned_dependencies(bottle, uninstalling))
      end
    end
  end
  return t
end


function Addon:uninstall(bottle, uninstalling, removed)
  if removed and removed[self.id] then return true end
  if installations.readonly then error("installation ledger is invalid; cannot safely change plugins") end
  if MASK[self.id] then if not uninstalling[self.id] then log.warning("won't uninstall masked addon " .. self.id) end uninstalling[self.id] = true return end
  local install_path = self:get_install_path(bottle)
  if self:is_core(bottle) then error("can't uninstall " .. self.id .. "; is a core addon") end
  if self:is_satisfied_by_bundled(bottle) then error("can't uninstall " .. self.id .. "; is a bundled addon") end
  local orphans = common.sort(common.grep(self:get_orphaned_dependencies(bottle), function(e) return not uninstalling or not uninstalling[e.id] end), function(a, b) return a.id < b.id end)
  -- debate about this being a full abort, vs. just not uninstalling the orphans; settled in favour of full abort. can be revisited.
  if #orphans > 0 and not uninstalling and not prompt("Uninstalling " .. self.id .. " will uninstall the following orphans: " .. common.join(", ", common.map(orphans, function(e) return e.id end)).. ". Do you want to continue?") then
    return false
  end
  common.each(orphans, function(e) e:uninstall(bottle, common.merge(uninstalling or {}, { [self.id] = true }), removed) end)
  if self.type == "meta" then
    if stage then stage.meta[self.id] = { dependencies = self.dependencies, uninstall = true } end
    log.action("Uninstalling meta " .. self.id .. ".", "green")
  else
    log.action("Uninstalling " .. self.type .. " located at " .. install_path, "green")
  end
  local incompatible_addons = common.grep(bottle:installed_addons(), function(p) return p:depends_on(self) and (not uninstalling or not uninstalling[p.id]) end)
  local should_uninstall = #incompatible_addons == 0 or uninstalling
  if not should_uninstall then
    should_uninstall = prompt(self.id .. " is depended upon by " .. common.join(", ", common.map(incompatible_addons, function(p) return p.id end)) .. ". Remove as well?")
    if not should_uninstall and self:is_explicitly_installed(bottle) and prompt(self.id .. " is explicitly installed. Mark as non-explicit?") then
      settings.installed = common.grep(settings.installed, function(e) return e ~= self.id end)
      return false
    end
  end
  if should_uninstall then
    for i,addon in ipairs(incompatible_addons) do
      if not addon:uninstall(bottle, common.merge(uninstalling or {}, { [self.id] = true }), removed) then return false end
    end
    local installation_key = installations.key(install_path)
    if stage and self.type ~= "meta" then
      local live = self:get_install_path_at(USERDIR)
      local rel = relative_addon(live)
      mark_target(rel, self.id)
      -- An unmanaged uninstall need not have a receipt to describe its dependencies.
      stage.targets[rel].dependencies = self.dependencies
      install_path, installation_key = stage.dir .. "/" .. stage.targets[rel].slot .. "/" .. rel, installations.key(live)
    end
    if self.type ~= "meta" then common.rmrf(install_path) end
    if installations.records[installation_key] then
      installations.records[installation_key] = nil
      installations.save()
    end
    if removed then removed[self.id] = true end
    bottle:invalidate_cache()
    return true
  end
  return false
end


function Repository.__index(self, idx) return rawget(self, idx) or Repository[idx] end
function Repository.new(hash)
  if hash.remote then
    if not hash.remote:find("^%w+:") and system.stat(hash.remote .. "/.git") then hash.remote = "file://" .. system.stat(hash.remote).abs_path end
    if not hash.remote:find("^https?:") and not hash.remote:find("^file:") then error("only repositories with http and file transports are supported (" .. hash.remote .. ")") end
  else
    if not hash.repo_path then error("requires a remote, or a repo_path") end
  end
  local self = setmetatable({
    commit = hash.commit,
    remote = hash.remote,
    branch = hash.branch,
    live = nil,
    addons = nil,
    repo_path = hash.repo_path or (CACHEDIR .. PATHSEP .. "repos" .. PATHSEP .. system.hash(hash.remote)),
    pragticals = {},
    last_retrieval = nil
  }, Repository)
  if not self:is_local() then
    if system.stat(self.repo_path) and not self.commit and not self.branch then
      -- In the case where we don't have a branch, and don't have a commit, check for the presence of `master` and `main`.
      if system.stat(self.repo_path .. PATHSEP .. "master") then
        self.branch = "master"
      elseif system.stat(self.repo_path .. PATHSEP .. "main") then
        self.branch = "main"
      else
        error("can't find branch for " .. self.remote .. " in " .. self.repo_path)
      end
    end
    if self.commit or self.branch then
      self.local_path = self.repo_path .. PATHSEP .. (self.commit or self.branch)
    end
  else
    self.local_path = self.repo_path
  end
  return self
end

function Repository:is_local()
  return self.remote == nil
end

function Repository.url(url)
  if type(url) == "table" then return (url.remote and (url.remote .. ":" .. (url.branch or url.commit)) or url.repo_path) end
  if not url:find("^%a+:") or (PLATFORM == "windows" and url:find("^%a:[/\\]")) then
    local stat = system.stat(url:gsub("[/\\]$", "")) or error("can't find repository " .. url)
    return common.grep(repositories, function(r) return r.repo_path == stat.abs_path end)[1] or Repository.new({ repo_path = stat.abs_path })
  end
  local e = url:reverse():find(":")
  local s = e and (#url - e + 1)
  local remote, branch_or_commit = url:sub(1, s and (s-1) or #url), s and url:sub(s+1)
  if remote == "https" or remote == "file" then remote, branch_or_commit = url, nil end
  if branch_or_commit and common.is_commit_hash(branch_or_commit) then
    return Repository.new({ remote = remote, commit = branch_or_commit })
  end
  return Repository.new({ remote = remote, branch = branch_or_commit })
end

function Repository.get_or_create(url)
  local repo = Repository.url(url)
  return common.grep(repositories, function(r)
    if not repo.remote then return repo.local_path == r.local_path end
    return r.remote == repo.remote and r.commit == repo.commit and r.branch == repo.branch
  end)[0] or repo
end

function Repository:parse_manifest(repo_id)
  if self.manifest then return self.manifest, self.remotes end
  if system.stat(self.local_path) then
    self.manifest_path = self.local_path .. PATHSEP .. "manifest.json"
    if not system.stat(self.manifest_path) then
      log.warning("Can't find manifest.json for " .. self:url() .. "; automatically generating manifest.")
      self:generate_manifest(repo_id)
    end
    local status, err = pcall(function()
      self.manifest = json.decode(common.read(self.manifest_path))
      self.addons = {}
      self.remotes = {}
      for i, metadata in ipairs(self.manifest["addons"] or self.manifest["plugins"] or {}) do
        table.insert(self.addons, Addon.new(self, metadata))
      end
      for i, metadata in ipairs(self.manifest["pragticals"] or {}) do
        table.insert(self.pragticals, Pragtical.new(self, metadata))
      end
      self.remotes = common.map(self.manifest["remotes"] or {}, function(r) return Repository.url(r) end)
    end)
    if not status then error("error parsing manifest for " .. self:url() .. ": " .. err) end
  end
  return self.manifest, self.remotes or {}
end


function Repository:generate_manifest(repo_id)
  if not self.local_path and not self.commit and not self.branch then error("requires an instantiation") end
  local path = self.local_path
  local addons, addon_map = {}, {}
  for _, folder in ipairs({ "plugins", "colors", "libraries", "fonts" }) do
    if system.stat(path .. PATHSEP .. "README.md") then -- If there's a README, parse it for a table like in our primary repository.
      for line in common.read(path .. PATHSEP .. "README.md"):gmatch("[^\r\n]+") do
        local _, _, name, path, description = line:find("^%s*%|%s*%[`([%w_]+)%??.-`%]%((.-)%).-%|%s*(.-)%s*%|%s*$")
        if name then
          local id = common.handleize(name)
          addon_map[id] = { id = id, description = description, name = name }
          if path:find("^http") then
            if path:find("%.lua") then
              addon_map[id].url = path
              local file = common.get(path, { callback = write_progress_bar })
              addon_map[id].checksum = system.hash(file)
            else
              path = path:gsub("\\", "")
              addon_map[id].remote = path
              pcall(function()
                local repo = Repository.url(path):add()
                addon_map[id].remote = path .. ":" .. (repo.branch or repo.commit)
              end)
            end
          else
            addon_map[id].path = path:gsub("%?.*$", "")
          end
        end
      end
    end
    if folder == "plugins" or system.stat(path .. PATHSEP .. folder) then
      local addon_dir = system.stat(path .. PATHSEP .. folder) and folder or ""
      local files = folder == "plugins" and system.stat(path .. PATHSEP .. "init.lua") and { "init.lua" } or system.ls(path .. PATHSEP .. addon_dir)
      for i, file in ipairs(files) do
        if file:find("%.lua$") then
          local filename = common.basename(file):gsub("%.lua$", "")
          local name = filename
          if name == "init" then name = repo_id or common.basename(self.remote or self.local_path) end
          if name ~= "init" then
            local type = folder == "libraries" and "library" or folder:sub(1, #folder - 1)
            local addon = { description = nil, id = common.handleize(name), name = name, mod_version = LATEST_MOD_VERSION, version = "0.1", path = (filename ~= "init" and (addon_dir .. PATHSEP .. file) or nil), type = type }
            for line in common.read(path .. PATHSEP .. addon_dir .. PATHSEP .. file):gmatch("[^\r\n]+") do
              local _, _, mod_version = line:find("%-%-.*mod%-version:%s*(%w+)")
              if mod_version then addon.mod_version = mod_version end
              local _, _, required_addon = line:find("require [\"']plugins%.([%w_-]+)")
              if required_addon and not CORE_PLUGINS[required_addon] then
                if required_addon ~= addon.id then
                  if not addon.dependencies then addon.dependencies = {} end
                  addon.dependencies[required_addon] = ">=0.1"
                end
              end
              local _, _, name_override = line:find("config%.plugins%.([%w_-]+)%s*=%s*common%.merge")
              if not repo_id and name_override then
                addon.name = name_override
                addon.id = common.handleize(name_override)
                addon.dependencies = common.delete(addon.dependencies, addon.id)
              end
            end
            if addon_map[addon.id] then
              addon = common.merge(addon, addon_map[addon.id])
              addon_map[addon.id].addon = addon
            end
            table.insert(addons, addon)
          end
        end
      end
    end
  end
  for k, v in pairs(addon_map) do
    if not v.addon then
      table.insert(addons, common.merge({ mod_version = LATEST_MOD_VERSION, version = "0.1" }, v))
    end
  end
  if #addons == 1 and not addons[1].path then addons[1].path = "." end
  table.sort(addons, function(a,b) return a.id:lower() < b.id:lower() end)
  common.write(path .. PATHSEP .. "manifest.json", json.encode({ addons = addons }, { pretty = true }))
end

function Repository:fetch_if_not_present()
  if self.local_path and system.stat(self.local_path) then return self end
  return self:fetch()
end

local function retry_fetch(path, progress, ref, depth)
  local status, err = pcall(system.fetch, path, progress, ref, depth, os.getenv("HTTPS_PROXY"))
  -- In the case where we get an "incomplete pack header" error, we want
  -- to retry, at least once, as this is a transient server-side error, I think.
  if not status and err and err:find("incomplete pack header") then
    status, err = pcall(system.fetch, path, progress, ref, depth, http_proxy_host, http_proxy_port)
  end
  if not status then error(err, 0) end
  return err
end

-- useds to fetch things from a generic place
function Repository:fetch()
  if self:is_local() then return self end
  if self.remote:find("^http") and NO_NETWORK then log.warning("ignoring fetch operation for " .. self.remote) return self end
  local path, temporary_path
  local status, err = pcall(function()
    if not self.branch and not self.commit then
      temporary_path = TMPDIR .. PATHSEP .. "transient-repo"
      common.rmrf(temporary_path)
      common.mkdirp(temporary_path)
      log.progress_action("Fetching " .. self.remote .. "...")
      system.init(temporary_path, self.remote)
      self.branch = retry_fetch(temporary_path, write_progress_bar)
      if not self.branch then error("Can't find remote branch for " .. self.remote) end
      self.branch = self.branch:gsub("^refs/heads/", "")
      path = self.repo_path .. PATHSEP .. self.branch
      self.local_path = path
      common.reset(temporary_path, self.branch, "hard")
    else
      path = self.local_path
      local exists = system.stat(path)
      if not exists then
        temporary_path = TMPDIR .. PATHSEP .. "transient-repo"
        common.rmrf(temporary_path)
        common.mkdirp(temporary_path)
        system.init(temporary_path, self.remote)
      end
      if not exists or self.branch then
        log.progress_action("Fetching " .. self.remote .. ":" .. (self.commit or self.branch) .. "...")
        local status, err = pcall(retry_fetch, temporary_path or path, write_progress_bar, self.commit or ("+refs/heads/" .. self.branch  .. ":refs/remotes/origin/" .. self.branch))
        if not status and err:find("cannot fetch a specific object") then
          retry_fetch(temporary_path or path, write_progress_bar, nil, true)
        elseif not status then
          error(err, 0)
        end
        common.reset(temporary_path or path, self.commit or self.branch, "hard")
      end
      self.manifest = nil
    end
    if temporary_path then
      common.mkdirp(common.dirname(path))
      common.rename(temporary_path, path)
    end
  end)
  if not status then
    if path then
      common.rmrf(path)
      local dir = common.dirname(path)
      if system.stat(dir) and #system.ls(dir) == 0 then common.rmrf(dir) end
    end
    error(err, 0)
  end
  return self
end

function Repository:add(pull_remotes, force_update)
  -- If neither specified then pull onto `master`, and check the main branch name, and move if necessary.
  local call_update = (force_update or UPDATE) and (self.local_path and system.stat(self.local_path))
  self:fetch_if_not_present()
  if call_update then self:update() end
  local manifest, remotes = self:parse_manifest()
  if pull_remotes then -- any remotes we don't have in our listing, call add, and add into the list
    for i, remote in ipairs(remotes) do
      if not common.first(repositories, function(repo) return repo.remote == remote.remote and repo.branch == remote.branch and repo.commit == remote.commit end) then
        remote:add(pull_remotes == "recursive" and "recursive" or false)
        table.insert(repositories, remote)
      end
    end
  end
  if system_bottle then system_bottle:invalidate_cache() end
  return self
end


function Repository:update(pull_remotes)
  if system_bottle and not system_bottle.all_addons_cache then system_bottle:all_addons() end
  installations.histories = {}
  local manifest, remotes
  if self.branch and (not self:url():find("^http") or not NO_NETWORK) then
    log.progress_action("Updating " .. self:url() .. "...")
    local status, err = pcall(retry_fetch, self.local_path, write_progress_bar, "+refs/heads/" .. self.branch  .. ":refs/remotes/origin/" .. self.branch)
    if not status then -- see https://github.com/lite-xl/lite-xl-plugin-manager/issues/85
      if not err:find("object not found %- no match for id") then error(err, 0) end
      common.rmrf(self.local_path)
      self:fetch()
      if system_bottle then system_bottle:invalidate_cache() end
      return self
    end
    common.reset(self.local_path, self.branch, "hard")
    self.manifest = nil
    manifest, remotes = self:parse_manifest()
  else
    manifest, remotes = self:parse_manifest()
  end
  if pull_remotes then -- any remotes we don't have in our listing, call add, and add into the list
    for i, remote in ipairs(remotes) do
      if not common.first(repositories, function(repo) return repo.remote == remote.remote and repo.branch == remote.branch and repo.commit == remote.commit end) then
        remote:add(pull_remotes == "recursive" and "recursive" or false)
        table.insert(repositories, remote)
      end
    end
  end
  if system_bottle then system_bottle:invalidate_cache() end
  return self
end


function Repository:remove()
  if not self:is_local() then
    common.rmrf(self.local_path)
    if #system.ls(self.repo_path) == 0 then common.rmrf(self.repo_path) end
  end
end


function Pragtical.__index(t, k) return Pragtical[k] end
function Pragtical.new(repository, metadata)
  if not metadata.version then error("pragtical entry requires a version") end
  local self = setmetatable(common.merge({
    repository = repository,
    tags = {},
    files = {}
  }, metadata), Pragtical)
  self.hash = system.hash((repository and repository:url() or "") .. "-" .. metadata.version .. common.join("", common.map(common.grep(self.files, function(f)
    return #common.intersection(f.arch, ARCH) > 0
  end), function(f) return f.url .. f.checksum end)))
  self.local_path = self:is_local() and self.path or (CACHEDIR .. PATHSEP .. "pragticals" .. PATHSEP .. self.version .. PATHSEP .. self.hash)
  self.binary_path = self.binary_path or { }
  self.datadir_path = self.datadir_path or (self.local_path .. PATHSEP .. "data")
  return self
end

function Pragtical:get_binary_path(arch)
  if self.binary_path and self.binary_path[arch or ARCH] then return self.binary_path[arch or ARCH] end
  return self.local_path .. PATHSEP .. "pragtical" .. get_executable_extension((arch or ARCH)[1])
end

function Pragtical:is_system() return system_bottle and system_bottle.pragtical == self end
function Pragtical:is_primary() return primary_pragtical == self end
function Pragtical:is_local() return not self.repository and self.path end
function Pragtical:is_manifest() return self.repository end
function Pragtical:is_compatible(addon) return not addon.mod_version or MOD_VERSION == "any" or compatible_modversion(self.mod_version, addon.mod_version) end
function Pragtical:is_installed(arch) return system.stat(self.local_path) ~= nil and self:get_binary_path(arch) end

function Pragtical:reference(reference_type, target, force)
  if reference_type == "share" then
    local share_folder = target .. PATHSEP .. "share" .. PATHSEP .. "pragtical"
    local binary_folder = target .. PATHSEP .. "bin"
    assert(system.stat(share_folder), "can't find share folder " .. share_folder)
    assert(system.stat(binary_folder), "can't find binary folder" .. binary_folder)
    log.action(string.format("Installing pragtical %s into %s and %s." , self.version, binary_folder, share_folder), "green")
    common.copy(self.datadir_path, share_folder .. PATHSEP .. "data")
    common.copy(self:get_binary_path(ARCH), bin_folder .. PATHSEP .. "pragtical" .. get_executable_extension(ARCH))
  elseif reference_type == "symlink" then
    log.action(string.format("Symlinking pragtical %s to %s." , self.version, target), "green")
    common.symlink(self:get_binary_path(ARCH), target)
  elseif reference_type == "bundle" then
    log.action(string.format("Bundling pragtical %s into %s." , self.version, target), "green")
    common.copy(self:get_binary_path(ARCH), target .. PATHSEP .. get_executable_extension(ARCH))
    common.copy(self.datadir_path, target .. PATHSEP .. "data")
  else
    error("unknown reference type: " .. reference_type)
  end
end

function Pragtical:install(arch)
  if self:is_installed(arch) and not REINSTALL then log.warning("pragtical " .. self.version .. " already installed") return end
  assert(not self:is_local(), "cannot install a local copy of pragtical")
  local local_path = self.local_path
  self.local_path = TMPDIR .. PATHSEP .. "pragticals" .. PATHSEP .. self.version
  common.rmrf(self.local_path)
  common.mkdirp(self.local_path)
  if system_bottle.pragtical == self then -- system pragtical. We have to copy it because we can't really set the user directory.
    local executable, datadir = common.path("pragtical" .. get_executable_extension(ARCH[1]))
    if not executable then error("can't find system pragtical executable") end
    local stat = system.stat(executable)
    executable = stat.symlink and stat.symlink or executable
    datadir = common.dirname(executable) .. PATHSEP .. "data"
    if not system.stat(datadir) then error("can't find system pragtical data dir") end
    common.copy(executable, self.local_path .. PATHSEP .. "pragtical")
    system.chmod(self.local_path .. PATHSEP .. "pragtical", 448) -- chmod to rwx-------
    common.copy(datadir, self.local_path .. PATHSEP .. "data")
  elseif self.path and not self.repository then -- local repository
    common.symlink(self:get_binary_path(), self.local_path .. PATHSEP .. "pragtical")
  else
    common.rmrf(local_path)
    if self.remote then
      system.init(self.local_path, self.remote)
      common.reset(self.local_path, self.commit or self.branch)
    end
    for i,file in ipairs(self.files or {}) do
      local file_arch = file.arch and (type(file.arch) == 'table' and file.arch or { file.arch })
      if file_arch and common.grep(ARCH, function(e) return common.grep(file_arch, function(a) return a == e end)[1] end)[1] then
        if not file.checksum then error("requires a checksum") end
        local basename = common.basename(file.url)
        local archive = assert(basename:find("%.zip$") or basename:find("%.tar%.gz$"), "pragtical files must be archives")
        local path = self.local_path .. PATHSEP .. (archive and basename or "pragtical")
        log.action("Downloading file " .. file.url .. "...")
        common.get(file.url, { target = path, checksum = file.checksum, callback = write_progress_bar })
        log.action("Downloaded file " .. file.url .. " to " .. path)
        if archive then
          log.progress_action("Extracting " .. basename .. "...")
          log.action("Extracting file " .. basename .. " in " .. self.local_path)
          system.extract(path, self.local_path)
          -- because this is a pragtical archive binary, we should expect to find a `pragtical` folder, containing the pragtical binary, and a data directory
          -- we want to move these into the primary directory, then delete the archive and the directory
          common.rename(self.local_path .. PATHSEP .. "pragtical", self.local_path .. PATHSEP .. "dir")
          common.rename(self.local_path .. PATHSEP .. "dir" .. PATHSEP .. "data", self.local_path .. PATHSEP .. "data")
          common.rename(self.local_path .. PATHSEP .. "dir" .. PATHSEP .. "pragtical" .. get_executable_extension(file_arch[1]), self.local_path .. PATHSEP .. "pragtical" .. get_executable_extension(file_arch[1]))
          common.rmrf(self.local_path .. PATHSEP .. "dir")
          common.rmrf(path)
        end
      end
    end
  end
  if not system.stat(self.local_path .. PATHSEP .. "pragtical" .. get_executable_extension(ARCH[1])) then error("can't find executable for pragtical " .. self.version .. "; does this release exist for " .. common.join(" & ", ARCH) .. "?") end
  common.rmrf(local_path)
  common.rename(self.local_path, local_path)
  self.local_path = local_path
end

function Pragtical:uninstall(force)
  if not system.stat(self.local_path) then error("pragtical " .. self.version .. " not installed") end
  if force or prompt("This will delete " .. self.local_path .. ". Are you sure you want to continue?") then
    log.action("Uninstalling pragtical " .. self.version .. " from "  .. self.local_path)
    common.rmrf(self.local_path)
  end
end


function Bottle.__index(t, k) return Bottle[k] end
function Bottle.new(metadata)
  local self = setmetatable({
    name = metadata.name,
    pragtical = metadata.pragtical,
    addons = metadata.addons,
    config = metadata.config,
    is_system = metadata.is_system,
    local_path = metadata.local_path
  }, Bottle)
  if not metadata.is_system then
    if self.addons then table.sort(self.addons, function(a, b) return (a.id .. ":" .. a.version) < (b.id .. ":" .. b.version) end) end
    self.hash = system.hash(self.name or (((self.pragtical and self.pragtical.version or "")) .. " " .. common.join(" ", common.map(self.addons, function(p)
      return (p.repository and p.repository:url() or "") .. ":" .. p.id .. ":" .. p.version
    end)) .. (metadata.config or "") .. (EPHEMERAL and "E" or "")))
    if not self.local_path then
      if self.name then
        self.local_path = BOTTLEDIR .. PATHSEP .. "named" .. PATHSEP .. self.name
      elseif EPHEMERAL then
        for i = 1, 1000 do
          self.local_path = BOTTLEDIR .. PATHSEP .. "auto" .. PATHSEP .. self.hash .. "-" .. i
          if not system.stat(self.local_path) then break elseif i == 1000 then error("can't create epehemeral bottle") end
        end
      else
        self.local_path = BOTTLEDIR .. PATHSEP .. "auto" .. PATHSEP .. self.hash
      end
    end
  end
  if self.name and self:is_constructed() then -- if we exist, and we have a name, find out what pragtical version we are
    local path = self.local_path .. PATHSEP .. "pragtical" .. get_executable_extension(ARCH[1])
    local s = system.stat(path)
    if s and s.symlink then
      self.pragtical = s and common.first(pragticals, function(l) return l:get_binary_path() == s.symlink end)
    elseif s then
      local hash = system.hash(path, "file")
      self.pragtical = common.first(pragticals, function(l) return system.hash(l:get_binary_path(), "file") == hash end)
    end
  end
  return self
end

function Bottle:is_constructed() return self.is_system or system.stat(self.local_path) end

local DEFAULT_CONFIG_HEADER = [[
local core = require "core"
local command = require "core.command"
local keymap = require "core.keymap"
local config = require "core.config"
local style = require "core.style"
]]

function Bottle:construct(hardcopy)
  if self.is_system then error("system bottle cannot be constructed") end
  if self:is_constructed() and not REINSTALL then error("bottle " .. (self.name or self.hash) .. " already constructed") end
  -- swap out the local path for a temporary path while we construct the bottle to make things atomic
  local local_path = self.local_path
  self.installation_root = local_path .. PATHSEP .. "user"
  self.pending_installations = {}
  self.local_path = TMPDIR .. PATHSEP .. "bottles" .. PATHSEP .. (self.name or self.hash)
  common.rmrf(self.local_path)

  if self.pragtical and (not self.pragtical:is_installed() or REINSTALL) and not self.pragtical:is_local() then self.pragtical:install() end
  common.mkdirp(self.local_path .. PATHSEP .. "user")
  common.write(self.local_path .. PATHSEP .. "user" .. PATHSEP .. "init.lua", self.config == "system" and system.stat(USERDIR .. PATHSEP .. "init.lua") and common.read(USERDIR .. PATHSEP .. "init.lua") or (DEFAULT_CONFIG_HEADER .. (MOD_VERSION == "any" and "config.skip_plugins_version = true\n" or "") .. (self.config or "")))

  if hardcopy == nil then
    hardcopy = SYMLINK == false
  end
  local pragtical = self.pragtical
  if SYMLINK ~= false and common.exists((pragtical or primary_pragtical).local_path .. PATHSEP .. "user") then
    log.warning("your " .. (pragtical and "specified" or "primary") .. " pragtical has a user folder next to it. creating a hard copy of pragtical for this bottle")
    pragtical = pragtical or primary_pragtical
    hardcopy = true
  end
  local construct = hardcopy and common.copy or common.symlink
  if pragtical then -- if no pragtical, we're assuming that we're using the system version with a PRAGTICAL_PREFIX environment variable.
    construct(pragtical:get_binary_path(), self.local_path .. PATHSEP .. "pragtical" .. get_executable_extension(ARCH[1]))
    if hardcopy then
      system.chmod(self.local_path .. PATHSEP .. "pragtical" .. get_executable_extension(ARCH[1]), 448) -- chmod to rwx-------\
    end
    construct(pragtical.datadir_path, self.local_path .. PATHSEP .. "data")
    if VERBOSE then log.action(string.format("Constructing bottle from %s, %s", pragtical:get_binary_path(), pragtical.datadir_path)) end
  end
  local installing = {}
  for i,addon in ipairs(self.addons) do
    if not installing[addon.id] then
      addon:install(self, installing)
    end
  end
  -- atomically move things
  common.rmrf(local_path)
  common.mkdirp(common.dirname(local_path))
  common.rename(self.local_path, local_path)
  self.local_path = local_path
  common.merge(installations.records, self.pending_installations)
  self.pending_installations = nil
  installations.save()
  self:invalidate_cache()
end


function Bottle:apply(addons, config)
  local changes = false
  local applying = {}
  local applied = {}
  local installed = {}

  for i, addons in ipairs(addons) do
    local installed_addons = common.grep(addons, function(addon) return addon:is_installed(self) or addon:is_core(self) end)
    if #installed_addons == 0 then
      addons[1]:install(self, applying)
      changes = true
      table.insert(installed, addons[1])
    else
      table.insert(installed, installed_addons[1])
    end
    applied[addons[1].id] = true
  end
  for i, addon in pairs(self:installed_addons()) do
    if #common.grep(installed, function(p) return p:depends_on(addon) end) == 0 then
      if not applied[addon.id] and not addon:is_core(self) and not addon:is_bundled(self) and addon.type ~= "meta" then
        addon:uninstall(self)
        changes = true
      end
    end
  end
  if config then
    common.write((self.is_system and USERDIR or self.local_path) .. PATHSEP .. "init.lua", config == 'system' and common.read(USERDIR .. PATHSEP .. "init.lua") or (config == 'default' and (DEFAULT_CONFIG_HEADER .. (MOD_VERSION == "any" and "config.skip_plugins_version = true\n" or "")) or config))
    changes = true
  end
  return changes
end

function Bottle:destruct()
  if self.is_system then error("system bottle cannot be destructed") end
  if not self:is_constructed() then error("bottle " .. (self.name or self.hash) .. " not constructed") end
  common.rmrf(self.local_path)
  installations.remove_tree(self.local_path)
end

function Bottle:run(args)
  args = args or {}
  local path = common.exists(self.local_path .. PATHSEP .. "pragtical" .. get_executable_extension(ARCH[1])) or (self.pragtical or primary_pragtical):get_binary_path()
  if not system.stat(path) then error("cannot find bottle executable " .. path) end
  if PLATFORM == "windows" and path:find(" ") then path = '"' .. path:gsub('"+', function(s) return s..s end) .. '"' end
  local line = path .. (#args > 0 and " " or "") .. table.concat(common.map(args, function(arg)
    if PLATFORM == "windows" then
      -- windows uses " for quotes and needs doubling quotes for escaping them
      return '"' .. arg:gsub('"+', function(s) return s..s end) .. '"'
    end
    return "'" .. arg:gsub("'", "'\"'\"'"):gsub("\\", "\\\\") .. "'"
  end), " ")
  if VERBOSE then log.action("Setting PRAGTICAL_USERDIR to " .. self.local_path .. PATHSEP .. "user") end
  system.setenv("PRAGTICAL_USERDIR", self.local_path .. PATHSEP .. "user")
  if VERBOSE then log.action("Running " .. line) end
  return os.execute(line)
end

local function get_repository_addons()
  local t, hash = { }, { }
  for i,p in ipairs(common.flat_map(repositories, function(r) return r.addons end)) do
    local id = p:get_unique_identifier()
    if not hash[id] then
      table.insert(t, p)
      hash[id] = p
      if not hash[p.id] then hash[p.id] = {} end
      table.insert(hash[p.id], p)
      if p:is_asset() and p.organization == "singleton" then
        local filename = common.handleize((p.path or (p.url and common.basename(p.url) or p.id)))
        if not hash[filename] then hash[filename] = {} end
        table.insert(hash[filename], p)
      end
    elseif hash[id].remote and not p.remote then
      for k,v in ipairs(t) do
        if v == hash[id] then
          t[k] = p
          break
        end
      end
      for k,v in ipairs(hash[p.id]) do
        if v == hash[id] then
          hash[p.id][k] = p
          hash[id] = p
          break
        end
      end
    end
  end
  return t, hash
end

function Bottle:invalidate_cache()
  self.all_addons_cache = nil
  self.installed_cache = nil
  self.installation_states = nil
end

function Bottle:all_addons()
  if self.all_addons_cache then return self.all_addons_cache end
  local t, hash = get_repository_addons()
  self.installation_states = {}
  for _, folder in ipairs({ "plugins", "libraries", "fonts", "colors" }) do
    local directory = (self.local_path and (self.local_path .. PATHSEP .. "user") or USERDIR) .. PATHSEP .. folder
    do
      for _, file in ipairs(addon_names(directory, true)) do
        local id = common.handleize(file:gsub("%.lua$", ""))
        if not installations.wanted[id] then installations.wanted[id] = true; installations.histories = {} end
      end
    end
  end
  for _, addon_type in ipairs({ "plugins", "libraries", "fonts", "colors" }) do
    local user_addons = {}
    local addon_paths = {
      (self.local_path and (self.local_path .. PATHSEP .. "user") or USERDIR) .. PATHSEP .. addon_type,
      self.pragtical.datadir_path .. PATHSEP .. addon_type
    }
    for i, addon_path in ipairs(addon_paths) do
      do
        for j, v in ipairs(addon_names(addon_path, i == 1)) do
          local id = common.handleize(v:gsub("%.lua$", ""))
          local live_path = addon_path .. PATHSEP .. v
          local path = i == 1 and overlay(live_path) or live_path
          if i == 1 then user_addons[id] = true end
          -- in the case where we have an existing plugin that targets a stub, then fetch that repository
          local fetchable = hash[id] and common.grep(hash[id], function(e) return e:is_stub() end)[1]
          if fetchable then fetchable:unstub() end
          local matching = i == 2 and not user_addons[id] and hash[id] and common.grep(hash[id], function(e)
            return e:matches_install_path(path, true)
          end)[1]
          local translations = { plugins = "plugin", libraries = "library", fonts = "font", colors = "color" }
          local state
          if i == 1 then
            local candidates = common.grep(hash[id] or {}, function(e) return e.repository and e.type == translations[addon_type] end)
            candidates.id, candidates.type = candidates[1] and candidates[1].id or id, translations[addon_type]
            state = installations.inspect(path, candidates, self, live_path)
            self.installation_states[installations.key(path)] = state
            matching = state.status == "installed" and common.grep(candidates, function(e)
              return state.record and state.record.version == installations.version(e) and installations.source_matches(state.record, e)
            end)[1] or nil
          end
          if (i ~= 2 or not user_addons[id]) and (not hash[id] or not matching) then
            local translations = {
              plugins = "plugin",
              libraries = "library",
              fonts = "font",
              colors = "color"
            }
            local metadata = state and state.record and common.merge({}, state.record.metadata) or {}
            common.merge(metadata, {
              id = id,
              type = (translations[addon_type] or "plugin"),
              location = (i == 2 and (CORE_PLUGINS[id] and "core" or "bundled")) or "user",
              organization = (v:find("%.lua$") and "singleton" or "complex"),
              local_path = path,
              mod_version = self.pragtical.mod_version,
              path = addon_type .. PATHSEP .. v,
              -- temporary fix upstream bug directly on our ppm fork
              -- which consists on checking if hash[id][1] is set
              description = ((hash[id] and hash[id][1]) and hash[id][1].description or nil),
              repo_path = ((hash[id] and hash[id][1]) and hash[id][1].local_path or nil),
              dependencies = ((hash[id] and hash[id][1]) and hash[id][1].dependencies or nil)
            })
            if state then
              metadata.installation_state = state
              metadata.version = state.record and state.record.version or nil
              metadata.unknown_version = not state.record
              metadata.dependencies = state.record and state.record.metadata.dependencies or {}
              metadata.mod_version = state.record and state.record.metadata.mod_version or metadata.mod_version
            end
            table.insert(t, Addon.new(nil, metadata))
            if not hash[id] then hash[id] = { t[#t] } end
          end
        end
      end
    end
  end
  -- Ensure we have at least one instance of each core plugin.
  for id, v in pairs(CORE_PLUGINS) do
    if not hash[id] then
      table.insert(t, Addon.new(nil, {
        id = id,
        type = "plugin",
        location = "core",
        organization = "singleton",
        local_path = nil,
        mod_version = self.pragtical.mod_version,
        path = "plugins" .. PATHSEP .. id .. ".lua"
      }))
    end
  end
  self.all_addons_cache = t
  return t
end

function Bottle:installed_addons()
  return common.grep(self:all_addons(), function(p) return p:is_installed(self) end)
end

-- ["deprecated", "language"] is things which are deprecated, OR a language.
-- ["deprecated,language"] are things which are deprecated, AND a langauge.
local function filter_match(field, filter)
  if not filter then return true end
  if not field then return false end
  local filters = type(filter) == "table" and filter or { filter }
  local fields = type(field) == "table" and field or { field }
  for i, filter in ipairs(filters) do
    local and_filters = { common.split(',', filter) }
    local match_count = 0
    for i,v in ipairs(and_filters) do
      local inverted = v:find("^!")
      local actual_filter = inverted and v:sub(2) or v
      if #fields > 0 then
        for k, field in ipairs(fields) do
          local matches = field:find("^" .. actual_filter .. "$")
          if (not inverted and matches) or (inverted and not matches) then
            match_count = match_count + 1
            break
          end
        end
      elseif inverted then
        match_count = match_count + 1
      end
    end
    if match_count == #and_filters then
      return true
    end
  end
  return false
end

local function addon_matches_filter(addon, filters)
  return filter_match(addon.author, filters["author"]) and
    filter_match(addon.tags, filters["tag"]) and
    filter_match(addon.status, filters["status"]) and
    filter_match(addon.stub, filters["stub"]) and
    filter_match(addon.dependencies, filters["dependency"]) and
    filter_match(addon.type, filters["type"]) and
    filter_match(addon.name or addon.id, filters["name"])
end

local transient_repos = {}

function Bottle:get_addon(id, version, filter)
  local candidates = {}
  local wildcard = id:find("%*$")
  filter = filter or {}
  local addons
  if filter.repository then
    local repo = Repository.get_or_create(filter.repository)
    repo:fetch_if_not_present():parse_manifest()
    addons = repo.addons or {}
  else
    addons = self:all_addons()
  end

  for i,addon in ipairs(addons) do
    if (common.first(addon.replaces or {}, function(replaces) return replaces == id end) or
      common.first(addon.provides or {}, function(provides) return provides == id end) or
      (addon.id == id or (wildcard and addon.id:find("^" .. id:sub(1, #id - 1))))) and
      match_version(addon.version, version) and (not filter.mod_version or not addon.mod_version or compatible_modversion(filter.mod_version, addon.mod_version)) and
      (not filter.type or addon.type == filter.type)
    then
      table.insert(candidates, addon)
    end
  end
  return table.unpack(common.sort(common.uniq(candidates), function (a,b)
    return (a.replaces == id and b.replaces ~= id) or ((a.id < b.id) and ((a.version or "") > (b.version or "")) and (not a:is_stub() and b:is_stub()))
  end))
end

local function get_repository(url)
  if not url then error("requires a repository url") end
  local r = Repository.url(url)
  for i,v in ipairs(repositories) do
    if ((v.repo_path and v.repo_path == r.repo_path) or (v.remote and v.remote == r.remote)) and v.branch == r.branch and v.commit == r.commit then
      return i, v
    end
  end
  return nil
end

function ppm.settings_save()
  if stage then stage.save_settings = true; return end
  common.write(CONFIGDIR .. PATHSEP .. "settings.json", json.encode(settings))
end


function ppm.repo_save()
  settings.repositories = common.map(repositories, function(r) return r:url() end)
  ppm.settings_save()
end


local DEFAULT_REPOS
function ppm.repo_init(repos)
  DEFAULT_REPOS = { Repository.url(DEFAULT_REPO_URL) }
  if not system.stat(CONFIGDIR .. PATHSEP .. "settings.json") then
    for i, repository in ipairs(repos or DEFAULT_REPOS) do
      table.insert(repositories, repository:add(true))
    end
    ppm.repo_save()
  end
end




function ppm.repo_add(...)
  for i, url in ipairs({ ... }) do
    local idx, repo = get_repository(url)
    if repo then -- if we're alreayd a repo, put this at the head of the resolution list
      table.remove(repositories, idx)
    else
      repo = Repository.url(url):add(AUTO_PULL_REMOTES and "recursive" or false)
    end
    table.insert(repositories, 1, repo)
    repo:update()
  end
  ppm.repo_save()
end


function ppm.repo_rm(...)
  for i, url in ipairs({ ... }) do
    local idx, repo = get_repository(url)
    if not repo then error("cannot find repository " .. url) end
    table.remove(repositories, idx)
    repo:remove()
  end
  ppm.repo_save()
end


function ppm.repo_update(...)
  local t = { ... }
  if #t == 0 then table.insert(t, false) end
  for i, url in ipairs(t) do
    local repo = url and get_repository(url)
    for i,v in ipairs(repositories) do
      if not repo or v == repo then
        v:update(AUTO_PULL_REMOTES and "recursive" or false)
      end
    end
  end
end

local function parseJSDate(date)
  -- Mon, 10 Nov 2025 20:01:24 GMT
  local dow, day, month, year, hour, minute, second, time_zone = date:match("(%w+),%s+(%d+)%s+(%w+)%s+(%d+)%s+(%d+):(%d+):(%d+)%s+GMT$")
  if not dow then return nil end
  local months = {
    ["Jan"] = 1,
    ["Feb"] = 2,
    ["Mar"] = 3,
    ["Apr"] = 4,
    ["May"] = 5,
    ["Jun"] = 6,
    ["Jul"] = 7,
    ["Aug"] = 8,
    ["Sep"] = 9,
    ["Oct"] = 10,
    ["Nov"] = 11,
    ["Dec"] = 12
  }
  return system.utctime({ year = year, month = months[month], day = day, hour = hour, min = minute, sec = second })
end

local function get_pragticals()
  return common.concat(pragticals, common.flat_map(repositories, function(e) return e.pragticals end))
end

function ppm.update_addon_repositories(...)
  ppm.repo_update(...)
  local updated_remotes = {}
  for _, repo in ipairs(repositories) do
    for _, addon in ipairs(repo.addons or {}) do
      if addon.remote and system.stat(addon:get_install_path(system_bottle)) and not updated_remotes[addon.remote] then
        Repository.url(addon.remote):add(false, true)
        updated_remotes[addon.remote] = true
      end
    end
  end
end

function ppm.update(...)
  ppm.update_addon_repositories(...)
  -- check to see if any files without checksums have changed if we can HEAD them and determine if they've been updated since we last
  for _, pragtical in ipairs(get_pragticals()) do
    if pragtical:is_installed() and not pragtical:is_local() then
      for _, file in ipairs(pragtical.files) do
        if file.checksum == "SKIP" and file.url and #common.intersection(file.arch, ARCH) > 0 then
          local stat = system.stat(pragtical.local_path)
          local status, err = pcall(common.head, file.url)
          if status and err then
            if err['last-modified'] then
              local lastModified = parseJSDate(err['last-modified'])
              if lastModified and lastModified > (stat.modified - 120) then
                log.action(string.format("SKIP checksum file in pragtical %s has been changed; %d vs. %d. Redownloading...", pragtical.version, stat.modified, lastModified))
                pragtical:uninstall(true)
                pragtical:install()
              else
                if VERBOSE then log.action(string.format("Checked modified times for %s; %s local, %s remote, no update required.", file.url, stat.modified, lastModified or "unknown")) end
              end
            else
              log.warning("Can't get last-modified date for " .. file.url)
            end
          else
            log.warning(err)
          end
        end
      end
    end
  end
end

function ppm.get_pragtical(version)
  if version == "primary" then return primary_pragtical end
  return common.first(get_pragticals(), function(pragtical) return pragtical.version == version end)
end

function ppm.pragtical_save()
  settings.pragticals = common.map(common.grep(pragticals, function(p) return (p:is_local() or not p:is_manifest()) and p.version ~= "system" end), function(p)
    return { version = p.version, mod_version = p.mod_version, path = p.path, binary_path = p.binary_path, datadir_path = p.datadir_path, primary = primary_pragtical == p, files = p.files }
  end)
  ppm.settings_save()
end

function ppm.pragtical_add(version, path)
  if not version then error("requires a version") end
  if not version:find("^%d") then error("versions must begin numerically (i.e. 2.1.1-debug)") end
  if common.first(pragticals, function(pragtical) return pragtical.version == version end) then error(version .. " pragtical already exists") end
  if path:find("^http") then
    table.insert(pragticals, Pragtical.new(nil, { version = version, mod_version = MOD_VERSION or LATEST_MOD_VERSION, files = { { arch = ARCH, url = path, checksum = "SKIP" } } }))
  else
    local binary_path  = BINARY or (path and(path .. PATHSEP .. "pragtical" .. get_executable_extension(ARCH[1])))
    local data_path = DATADIR or (path and (path .. PATHSEP .. "data"))
    local binary_stat = assert(system.stat(binary_path), "can't find binary path " .. binary_path)
    local data_stat = assert(system.stat(data_path), "can't find data path " .. data_path)
    local path_stat = assert(system.stat(path:gsub(PATHSEP .. "$", "")), "can't find pragtical path " .. path)
    local mod_version = MOD_VERSION
    if mod_version == "any" or not mod_version then
      mod_version = common.read(data_path .. PATHSEP .. "core" .. PATHSEP .. "start.lua"):match("MOD_VERSION_MAJOR%s=%s(%d+)")
    end
    table.insert(pragticals, Pragtical.new(nil, { version = version, binary_path = { [ARCH[1]] = binary_stat.abs_path }, datadir_path = data_stat.abs_path, path = path_stat.abs_path, mod_version = mod_version or LATEST_MOD_VERSION }))
  end
  ppm.pragtical_save()
end

function ppm.pragtical_rm(version)
  if not version then error("requires a version") end
  local pragtical = ppm.get_pragtical(version) or error("can't find pragtical version " .. version)
  pragticals = common.grep(pragticals, function(l) return l ~= pragtical end)
  ppm.pragtical_save()
end

function ppm.pragtical_install(version)
  if not version then error("requires a version") end
  (ppm.get_pragtical(version) or error("can't find pragtical version " .. version)):install()
end


function ppm.pragtical_switch(version, target)
  primary_pragtical = (ppm.get_pragtical(version) or error("can't find pragtical version " .. version))
  ppm.pragtical_save()
  -- If we're not a package manager version, then allow for a symlink to be placed in the user's path.
  -- Automatic determination of *where* to place the symlink is complicated.
  if DEFAULT_RELEASE_URL and #DEFAULT_RELEASE_URL > 0 then
    if not primary_pragtical:is_installed() then primary_pragtical:install() end
    -- first, we check where the current pragtical is on the path:
    local pragtical_binary = BINARY or common.path("pragtical" .. get_executable_extension(PLATFORM)), "can't find executable"
    local find_new_location = target or not pragtical_binary
    if pragtical_binary then
      local stat = assert(system.stat(pragtical_binary), "can't stat pragtical binary " .. pragtical_binary)
      if SYMLINK ~= false and (stat.symlink or pragtical_binary) == primary_pragtical:get_binary_path() then
        if VERBOSE then log.warning("pragtical " .. primary_pragtical.version .. " is already first on path, making no changes.") end
        return
      end
      -- from there, identify what type of pragtical install this is: in a /share /bin situation, a symlink, or a portable-ish structure.
      local bin_folder = common.dirname(pragtical_binary)
      local usr_folder = common.dirname(bin_folder)
      local share_folder = usr_folder .. PATHSEP .. "share" .. PATHSEP .. "pragtical"
      if not target then
        if stat.symlink then
          -- if the symlinked install corresponds to a pragtical we have on record, then it's likely managed by ppm and can be changed freely.
          if common.first(get_pragticals(), function(l) return l:get_binary_path() == stat.symlink end) then
            common.rmrf(pragtical_binary)
            if SYMLINK == false then
              primary_pragtical:reference("bundle", bin_folder)
            else
              primary_pragtical:reference("symlink", pragtical_binary)
            end
          else
            -- this is a symlink to somewhere else
            -- if that's the case the case, then find a better place on the path to place our symlink/bundle
            find_new_location = true
          end
        elseif system.stat(share_folder) and bin_folder:find("bin$") and not system.stat(bin_folder .. PATHSEP .. "data") then
          -- /bin /share sitatuion
          if REINSTALL then
            -- nuke the binary and /share/pragtical folders
            common.rmrf(pragtical_binary)
            common.rmrf(share_folder)
            if SYMLINK then
              primary_pragtical:reference("symlink", pragtical_binary)
            else
              primary_pragtical:reference("share", usr_folder)
            end
          else
            -- if we're not reinstalling, find a better place for this bundle
            find_new_location = true
          end
        elseif system.stat(bin_folder .. PATHSEP .. "data") then
          -- portable ish install
          if REINSTALL then
            common.rmrf(bin_folder .. PATHSEP .. "pragtical")
            common.rmrf(bin_folder .. PATHSEP .. "data")
            if SYMLINK then
              primary_pragtical:reference("symlink", bin_folder)
            else
              primary_pragtical:reference("bundle", bin_folder)
            end
          else
            find_new_location = true
          end
        else
          error("unsupported pragtical format (possbily AIO?), please specify a specific switch path")
        end
      end
    end
    if find_new_location then
      -- find a place on the PATH to place a symlink or bundle, or share reference.
      -- it must be BEFORE pragtical_binary in the path
      -- if it is not possible to find a place to put the new binary, then replace the binary with a prompt
      -- start from the extant path location,
      local binary_index = nil
      local paths
      if target then
        paths = { target, common.dirname(pragtical_binary) }
      else
        paths = common.split(":", os.getenv("PATH"))
        for i, path in ipairs(paths) do
          if pragtical_binary:find(path, 1, true) == 1 then
            binary_index = i
            break
          end
        end
      end
      for i = binary_index - 1, 1, -1 do
        -- check to see if we can modify this folder (i.e. did we sudo)
        local directory = paths[i]
        local tmp_path = directory .. PATHSEP .. ".ppm-test"
        local f = common.fopen(tmp_path, "ab")
        if f then f:close() end
        common.rmrf(tmp_path)
        if f then
          if SYMLINK ~= false then
            if prompt(string.format("Install symlink to pragtical %s in %s?", primary_pragtical.version, paths[i])) then
              primary_pragtical:reference("symlink", paths[i] .. PATHSEP .. common.basename(primary_pragtical:get_binary_path()))
            end
          elseif path:find("bin$") and system.stat(common.dirname(paths[i]) .. PATHSEP .. "share") then
            if prompt(string.format("Install pragtical %s into %s and %s?", primary_pragtical.version, paths[i], common.dirname(paths[i]) .. PATHSEP .. "share")) then
              primary_pragtical:reference("share", common.dirname(paths[i]))
            end
          else
            if prompt(string.format("Install pragtical %s into %s as a bundle?", primary_pragtical.version, paths[i])) then
              primary_pragtical:reference("bundle", paths[i])
            end
          end
        end
      end
      assert(i > 0, "Can't find a good place to place a reference to pragtical. Either supply a path, adjust your $PATH or `sudo ppm switch`.")
    end
  end
end


function ppm.pragtical_uninstall(version)
  (ppm.get_pragtical(version) or error("can't find pragtical version " .. version)):uninstall()
end


function ppm.pragtical_list()
  local result = { ["pragticals"] = { } }
  local max_version = 0
  for i,pragtical in ipairs(pragticals) do
    table.insert(result["pragticals"], {
      version = pragtical.version,
      mod_version = pragtical.mod_version,
      tags = pragtical.tags,
      is_installed = pragtical:is_installed(),
      status = (pragtical:is_installed() or pragtical:is_system()) and (pragtical:is_local() and "local" or "installed") or "available",
      local_path = pragtical:is_installed() and pragtical.local_path or nil,
      datadir_path = pragtical:is_installed() and pragtical.datadir_path or nil,
      binary_path = pragtical:is_installed() and pragtical.binary_path or nil,
      files = pragtical.files
    })
    max_version = math.max(max_version, #pragtical.version)
  end
  for i,repo in ipairs(repositories) do
    if not repo.pragticals then error("can't find pragtical for repo " .. repo:url()) end
    for j, pragtical in ipairs(repo.pragticals) do
      if not common.first(result["pragticals"], function(l) return l.version == pragtical.version end) then
        table.insert(result["pragticals"], {
          version = pragtical.version,
          mod_version = pragtical.mod_version,
          repository = repo:url(),
          tags = pragtical.tags,
          is_installed = pragtical:is_installed(),
          status = (pragtical:is_installed() or pragtical:is_system()) and (pragtical:is_local() and "local" or "installed") or "available",
          local_path = pragtical:is_installed() and pragtical.local_path
        })
        max_version = math.max(max_version, #pragtical.version)
      end
    end
  end
  if JSON then
    io.stdout:write(json.encode(result) .. "\n")
  else
    if VERBOSE then
      for i, pragtical in ipairs(result["pragticals"]) do
        if i ~= 0 then print("---------------------------") end
        print("Version:       " .. pragtical.version)
        print("Status:        " .. pragtical.status)
        print("Mod-Version:   " .. (pragtical.mod_version or "unknown"))
        print("Tags:          " .. common.join(", ", pragtical.tags))
      end
    else
      max_version = max_version + 2
      print(string.format("%" .. max_version .. "s | %10s | %s", "Version", "Status", "Location"))
      print(string.format("%" .. max_version .."s | %10s | %s", "-------", "---------", "---------------------------"))
      for i, pragtical in ipairs(result["pragticals"]) do
        print(string.format("%" .. max_version .. "s | %10s | %s",
          (common.first(pragtical.tags, function(t) return t == "primary" end) and "* " or "") .. pragtical.version,
          pragtical.status,
          (pragtical.is_installed and pragtical.local_path or pragtical.repository))
        )
      end
    end
  end
end

local function is_argument_repo(arg)
  return arg:find("^http") or arg:find("[\\/]") or arg == "."
end

local function is_pragtical_bundle(arg)
  return arg:find("^http") and (arg:find("%.tar%.gz$") or arg:find("%.zip$"))
end

function ppm.retrieve_addons(pragtical, arguments, filters)
  local addons = {}
  local i = 1
  while i <= #arguments do
    if arguments[i] == "--" then break end
    local str = arguments[i]
    if is_argument_repo(str) and not str:find("@") then
      table.insert(repositories, 1, Repository.url(str):add(AUTO_PULL_REMOTES, EPHEMERAL and str:find("^http")))
      system_bottle:invalidate_cache()
      repositories[1].explicit = true
    else
      local repo, remainder = common.split("@", str)
      if not remainder then repo = nil end
      local id, version = common.split(":", remainder or str)
      local potentials = { system_bottle:get_addon(id, version, common.merge({ mod_version = (MOD_VERSION ~= "any" and (MOD_VERSION or pragtical.mod_version)), repository = repo }, filters or {})) }
      local uniq = {}
      local found_one = false
      for i, addon in ipairs(potentials) do
        if addon:is_core(system_bottle) then
          uniq[addon.id] = addon
          found_one = true
        elseif not addon:is_orphan(system_bottle) and not uniq[addon.id] then
          uniq[addon.id] = addon
          found_one = true
        end
        if i > 1 and uniq[addon.id] and uniq[addon.id] ~= addon and addon.repository and addon.repository.explicit and compare_version(addon.version, uniq[addon.id].version) < 0 then
          log.warning("your explicitly specified repository " .. addon.repository:url() .. " has a version of " .. addon.id .. " lower than that in " .. uniq[addon.id].repository:url() .. " (" .. addon.version .. " vs. " .. uniq[addon.id].version ..
            "; in order to use the one in your specified repo, please specify " .. addon.id .. ":" .. addon.version)
        end
      end
      if not found_one then error("can't find addon " .. str) end
      table.insert(addons, potentials)
    end
    i = i + 1
  end
  return addons, i
end

function ppm.apply(...)
  local arguments = { ... }
  local addons, i = ppm.retrieve_addons(system_bottle.pragtical, arguments)
  if #arguments >= i then error("invalid use of --") end
  local changed = system_bottle:apply(addons, CONFIG)
  if JSON then
    io.stdout:write(json.encode({ changed = changed }) .. "\n")
  else
    log.action(changed and "Successfully applied addon list to system bottle." or "No changes made to system bottle.", "green")
  end
end

function ppm.retrieve_installable_addons(pragtical, arguments, filters)
  local potential_addons, i = ppm.retrieve_addons(pragtical, arguments, filters)
  return common.map(potential_addons, function(potentials)
    return common.grep(potentials, function(addon)
      return not addon:is_core(system_bottle) and not addon:is_orphan(system_bottle)
    end)[1]
  end), i
end

function ppm.pragtical_run(...)
  local bottle = nil
  local version, version_idx = "primary", 1
  local arguments = { }
  for i,v in ipairs({ ... }) do
    if v:find("^%d+") or v == "system" or v == "primary" then
      assert(version == "primary", "cannot specify multiple versions: " .. v .. ", " .. version)
      version, version_idx = v, i
    elseif i == 1 and is_pragtical_bundle(v) then
      table.insert(pragticals, Pragtical.new(nil, { version = "transient", mod_version = MOD_VERSION or LATEST_MOD_VERSION, files = { { arch = ARCH, checksum = "SKIP", url = v } } }))
      version = "transient"
    elseif i == 1 then
      bottle = ppm.get_bottle(v)
      if not bottle then table.insert(arguments, v) end
    else
      table.insert(arguments, v)
    end
  end
  if arguments[1] and is_argument_repo(arguments[1]) and not arguments[1]:find("@") then
    table.insert(repositories, 1, Repository.url(arguments[1]):add(AUTO_PULL_REMOTES, EPHEMERAL and arguments[1]:find("^http")))
    system_bottle:invalidate_cache()
    repositories[1].explicit = true
    table.remove(arguments, 1)
  end
  local pragtical = (bottle and bottle.pragtical) or ppm.get_pragtical(version) or error("can't find pragtical version " .. version)
  local addons, i = ppm.retrieve_installable_addons(pragtical, arguments)
  bottle = bottle or Bottle.new({ pragtical = pragtical, addons = addons, config = CONFIG })
  if not bottle:is_constructed() or REINSTALL then bottle:construct() end
  return function()
    bottle:run(common.slice(arguments, i + 1))
    if EPHEMERAL then bottle:destruct() end
  end
end


function ppm.install(type, ...)
  local arguments = { ... }
  for i, identifier in ipairs(arguments) do
    local id, version = common.split(":", identifier)
    if id == "pragtical" then ppm.pragtical_install(version)
      table.remove(arguments, i)
      break
    end
  end
  local to_install = {}
  local to_explicitly_install = {}

  local potential_addon_list = ppm.retrieve_addons(system_bottle.pragtical, arguments, { type = type })
  for i, potential_addons in ipairs(potential_addon_list) do
    local id = potential_addons[1].id
    local addons = common.grep(potential_addons, function(e) return e:is_installable(system_bottle) and (not e:is_installed(system_bottle) or REINSTALL) end)
    if REINSTALL then table.sort(addons, function(a, b) return compare_version(installations.version(a), installations.version(b)) > 0 end) end
    if #addons == 0 and #potential_addons == 0 then error("can't find " .. (type or "addon") .. " " .. id .. " mod-version: " .. (system_bottle.pragtical.mod_version or 'any')) end
    if #addons == 0 then
      log.warning((potential_addons[1].type or "addon") .. " " .. id .. " already installed")
      if not common.first(settings.installed, id) then table.insert(to_explicitly_install, id) end
    else
      for j,v in ipairs(addons) do
        if not common.first(settings.installed, v.id) then table.insert(to_explicitly_install, v.id) end
        table.insert(to_install, v)
      end
    end
  end
  if #to_install == 0 and #potential_addon_list == 0 then error("no addons specified for install") end
  local installing = {}
  installations.replacements = {}
  if REINSTALL then
    for _, addons in ipairs(potential_addon_list) do installations.replacements[addons[1].id] = true end
  end
  common.each(to_install, function(e)
    if not installing[e.id] and (REINSTALL or not e:is_installed(system_bottle)) then
      e:install(system_bottle, installing)
    end
  end)
  settings.installed = common.concat(settings.installed, to_explicitly_install)
  installations.replacements = {}
  ppm.settings_save()
end

local function get_table(headers, rows, options)
  local maxes = common.map(headers, function(h) return #h end)
  for i,row in ipairs(rows) do for k,v in ipairs(row) do
    if type(v) == "table" then v = table.concat(v, ", ") else v = tostring(v) end
    maxes[k] = math.max(#v, maxes[k] or 0)
  end end
  local strs = {}
  table.insert(strs, "| " .. table.concat(common.map(headers, function(v, i) return v .. string.rep(" ", maxes[i] - #v) end), " | ") .. " |")
  table.insert(strs, "| " .. table.concat(common.map(headers, function(v, i) return string.rep("-", maxes[i]) end), " | ") .. " |")
  for i,row in ipairs(rows) do
    table.insert(strs, "| " .. table.concat(common.map(row, function(v, i)
      if type(v) == "table" then v = table.concat(v, ", ") else v = tostring(v) end
      return v .. string.rep(" ", maxes[i] - #v)
    end), " | ") .. " |")
  end
  return table.concat(strs, "\n")
end

local function get_addon_status(addon)
  if addon.installation_state then return addon.installation_state.status
  elseif addon:is_satisfied_by_bundled(system_bottle) then
    return "bundled"
  elseif addon.repository then
    if addon:is_installed(system_bottle) then
      return "installed"
    end
    return system_bottle.pragtical:is_compatible(addon) and "available" or "incompatible"
  elseif addon:is_bundled(system_bottle) then
    return "bundled"
  elseif addon:is_core(system_bottle) then
    return "core"
  elseif addon:is_upgradable(system_bottle) then
    return "upgradable"
  end
  return "orphan"
end

local function print_addon_info(type, addons, filters, pending)
  local max_id = 4
  local plural = (type or "addon") .. "s"
  local result = { [plural] = { } }
  for j,addon in ipairs(addons) do
    max_id = math.max(max_id, #addon.id)
    local url
    if addon.remote then url = addon.remote:gsub(":%w+$", "")
    elseif addon.url then url = addon.url
    elseif addon.path and addon.path:find(".lua$") then url = string.format("%s?raw=1", addon.path)
    elseif addon.path then url = addon.path end
    local status = get_addon_status(addon)
    local state = addon.installation_state or (system_bottle.installation_states and
      system_bottle.installation_states[installations.key(addon:get_install_path(system_bottle))])
    local installed = addon.installation_state or (state and addon:is_installed(system_bottle))
    local version = installed and state.record and state.record.version or (not installed and installations.version(addon) or nil)
    local available_version = installed and state.available_version or nil
    local version_display = version or "unknown"
    if status == "upgradable" then
      version_display = version == available_version and (version .. " (update available)") or (version_display .. " -> " .. available_version)
    end
    local hash = {
      id = addon.id,
      status = status,
      stub = (addon:is_stub() and "git" or false),
      name = addon.name or addon.id,
      version = version,
      version_display = version_display,
      installed_version = installed and version or nil,
      available_version = available_version,
      protected = state and state.protected or false,
      dependencies = addon.dependencies,
      remote = addon.remote,
      description = addon.description,
      author = addon.extra and addon.extra.author or (addon:is_core(system_bottle) and "pragtical") or nil,
      extra = addon.extra,
      mod_version = addon.mod_version or LATEST_MOD_VERSION,
      tags = addon.tags,
      type = addon.type,
      organization = addon.organization,
      repository = addon.repository and addon.repository:url() or (installed and state.record and state.record.repository or nil),
      path = addon:get_path(system_bottle),
      repo_path = addon.repo_path or (addon.repository and addon.repository.local_path or nil),
      url = url
    }
    if pending or (JSON and PLATFORM == "windows") then
      if status == "available" then
        local prefix = addon.type .. ":" .. addon.id .. ":" .. version .. ":"
        hash.pending_key = prefix .. "catalog:" .. (addon.catalog_repository or hash.repository)
        hash.pending_source_key = prefix .. "source:" .. hash.repository
        if not hash.protected then
          hash.queue_key, hash.queue_fallback = "install:" .. addon.id .. ":" .. version, "install:" .. addon.id
        end
      elseif status ~= "incompatible" then
        hash.pending_key = installations.key(addon:get_install_path(system_bottle))
        if status ~= "bundled" and status ~= "core" and addon.id ~= "plugin_manager" then
          hash.queue_key = "user:" .. addon.id
          if status == "upgradable" and not hash.protected then hash.queue_fallback = "upgrade:*" end
        end
      end
      if pending then
        hash.pending_action = pending[hash.pending_key] or pending[hash.pending_source_key] or pending[hash.queue_key]
          or (not pending["except:" .. addon.id] and pending[hash.queue_fallback] or nil)
      end
    end
    if addon_matches_filter(hash, filters or {}) then
      table.insert(result[plural], hash)
    end
  end
  if JSON then
    io.stdout:write(json.encode(result) .. "\n")
  elseif #result[plural] > 0 then
    local sorted = common.sort(result[plural], function(a,b) return a.id < b.id end)
    if not VERBOSE and not TABLE and not RAW then
      TABLE = { "id", "version", "type", "mod_version", "status" }
    end
    if TABLE then
      local addons = common.grep(sorted, function(addon) return addon.status ~= "incompatible" end)
      print(get_table(HEADER or common.map(TABLE, function(header)
        if _G.type(header) == "function" then header = header() end
        return ("" .. header:gsub("^.*%.", ""):gsub("^%l", string.upper):gsub("_", " "))
      end), common.map(result[plural], function(addon)
        return common.map(TABLE, function(header)
          if _G.type(header) == "function" then
            return header(addon)
          else
            local t = addon
            for i,v in ipairs({ common.split("%.", header) }) do
              t = t[v]
              if _G.type(t) ~= "table" then break end
            end
            return t or (header == "version" and "unknown" or "")
          end
        end)
      end)))
    elseif RAW then
      local addons = common.grep(sorted, function(addon) return addon.status ~= "incompatible" end)
      print(common.join("\n", common.map(result[plural], function(addon)
        return common.join("\t", common.map(RAW, function(header) return _G.type(header) == "function" and header(addon) or addon[header] or "" end))
      end)))
    else
      for i, addon in ipairs(sorted) do
        if i ~= 0 then print("---------------------------") end
        print("ID:            " .. addon.id)
        print("Name:          " .. addon.name)
        print("Version:       " .. (addon.version_display or "unknown"))
        print("Status:        " .. addon.status)
        print("Author:        " .. (addon.author or ""))
        print("Type:          " .. addon.type)
        print("Orgnization:   " .. addon.organization)
        print("Repository:    " .. (addon.repository or "orphan"))
        print("Remote:        " .. (addon.remote or ""))
        print("Description:   " .. (addon.description or ""))
        print("Mod-Version:   " .. (addon.mod_version or "unknown"))
        print("Dependencies:  " .. json.encode(addon.dependencies))
        print("Tags:          " .. common.join(", ", addon.tags))
        print("Path:          " .. (addon.path or ""))
      end
    end
  end
end


function ppm.unstub(type, ...)
  local addons = {}
  local arguments = { ... }
  for i, potential_addon in ipairs(ppm.retrieve_addons(primary_pragtical, arguments)) do
    local stubbed_addons = common.grep(potential_addon, function(e) return e:is_stub() end)
    assert_warning(#stubbed_addons > 0, (potential_addon[1].type or "addon") .. " " .. potential_addon[1].id .. " already unstubbed")
    common.each(stubbed_addons, function(e) e:unstub() end)
    addons = common.concat(addons, stubbed_addons)
  end
  print_addon_info(nil, addons)
end


function ppm.addon_uninstall(type, ...)
  local targets, seen = {}, {}
  -- Resolve every target before removing anything; dependency cleanup may remove later targets.
  for _, id in ipairs({ ... }) do
    local addons = { system_bottle:get_addon(id, nil, { type = type }) }
    if #addons == 0 then error("can't find addon " .. id) end
    local installed_addons = common.grep(addons, function(e) return e:is_installed(system_bottle) and not e:is_core(system_bottle) and not e:is_satisfied_by_bundled(system_bottle) end)
    if #installed_addons == 0 then
      local bundled_addon = common.grep(addons, function(e) return e:is_satisfied_by_bundled(system_bottle) end)[1]
      if not bundled_addon then error("addon " .. id .. " not installed") end
      installed_addons = { bundled_addon }
    end
    if not seen[id] then
      seen[id] = true
      targets[#targets + 1] = installed_addons
    end
  end
  local removed = {}
  local ok, err = pcall(function()
    for _, addons in ipairs(targets) do
      for _, addon in ipairs(addons) do
        if not removed[addon.id] then
          if addon:is_satisfied_by_bundled(system_bottle) then
            if addon:is_explicitly_installed(system_bottle) then
              log.action("Unmarking bundled " .. addon.type .. " " .. addon.id .. " as explicitly installed.", "green")
            else
              log.action("No user-installed " .. addon.type .. " " .. addon.id .. " to uninstall.", "green")
            end
            removed[addon.id] = true
          else
            addon:uninstall(system_bottle, nil, removed)
          end
        end
      end
    end
  end)
  settings.installed = common.grep(settings.installed, function(id) return not removed[id] end)
  ppm.settings_save()
  if not ok then error(err, 0) end
end

function ppm.addon_reinstall(type, ...)
  local previous = REINSTALL
  REINSTALL = true
  local ok, err = pcall(ppm.install, type, ...)
  REINSTALL = previous
  if not ok then error(err, 0) end
end

function ppm.repo_list()
  if JSON then
    io.stdout:write(json.encode({ repositories = common.map(repositories, function(repo) return { remote = repo.remote, commit = repo.commit, branch = repo.branch, path = repo.local_path, remotes = common.map(repo.remotes or {}, function(r) return r:url() end)  } end) }) .. "\n")
  else
    for i, repository in ipairs(repositories) do
      local _, remotes = repository:parse_manifest()
      if i ~= 0 then print("---------------------------") end
      if not repository:is_local() then print("Remote :  " .. repository:url()) end
      print("Path   :  " .. repository.local_path)
      print("Remotes:  " .. json.encode(common.map(repository.remotes or {}, function(r) return r:url() end)))
    end
  end
end

function ppm.describe()
  local repo_urls = common.grep(common.map(repositories, function(e) return e:url() end), function(url) return #common.grep(DEFAULT_REPOS, function(r) return r:url() == url end) == 0  end)
  print("ppm run " .. common.join(" ", { system_bottle.pragtical.version, table.unpack(repo_urls) }) .. " " .. common.join(" ", common.map(system_bottle:installed_addons(), function(p) return p.id .. (p.version and (":" .. p.version) or "") end)))
end

function ppm.addon_upgrade(excluded)
  local installing = {}
  local upgraded = {}
  for _,addon in ipairs(system_bottle:installed_addons()) do
    if stage and addon.id == "plugin_manager" then
      log.warning("Skipping Plugin Manager itself during startup upgrades")
    elseif addon.installation_state and addon.installation_state.protected then
      log.warning("Skipping protected " .. addon.id .. "; explicitly reinstall to replace local or modified files")
    elseif not (excluded and excluded[addon.id]) and not upgraded[addon.id] and not addon:is_core(system_bottle) and not addon:is_bundled(system_bottle) then
      local candidates = common.grep({ system_bottle:get_addon(addon.id) }, function(candidate)
        return candidate.repository and
          candidate:is_installable(system_bottle) and
          system_bottle.pragtical:is_compatible(candidate) and
          (not addon.installation_state or not addon.installation_state.record or installations.source_matches(addon.installation_state.record, candidate)) and
          not candidate:is_installed(system_bottle) and
          (addon:is_upgradable(system_bottle) or (addon.version and compare_version(addon.version, installations.version(candidate)) < 0))
      end)
      local upgrade = common.sort(candidates, function(a, b) return compare_version(installations.version(a), installations.version(b)) > 0 end)[1]
      if upgrade then
        upgrade:install(system_bottle, installing)
        upgraded[upgrade.id] = true
      end
    end
  end
end

function ppm.self_upgrade(release)
  if not DEFAULT_RELEASE_URL or #DEFAULT_RELEASE_URL == 0 then error("self-upgrade has been disabled on ppm version " .. VERSION .. "; please upgrade it however you installed it") end
  release = release or "latest"
  local release_url = release and release:find("^https://") and release or (DEFAULT_RELEASE_URL:gsub("%%r", release))
  local stat = EXEFILE and system.stat(EXEFILE)
  if not stat then error("can't find ppm at " .. EXEFILE) end
  local new_temporary_file = SYSTMPDIR ..  PATHSEP .. "ppm.upgrade"
  local old_temporary_file = SYSTMPDIR ..  PATHSEP .. "ppm.backup"
  common.rmrf(new_temporary_file)
  common.rmrf(old_temporary_file)
  local status, err = pcall(common.get, release_url, { cache = SYSTMPDIR, target = new_temporary_file, callback = write_progress_bar })
  if not status then error("can't find release for ppm at " .. release_url .. (VERBOSE and (": " .. err) or  "")) end
  if common.is_path_different(new_temporary_file, EXEFILE) then
    status, err = pcall(common.rename, EXEFILE, old_temporary_file)
    if not status then error("can't move ppm executable; do you need to " .. (PLATFORM == "windows" and "run as administrator" or "be root") .. "?" .. (VERBOSE and ": " .. err or "")) end
    common.rename(new_temporary_file, EXEFILE)
    system.chmod(EXEFILE, stat.mode)
    if PLATFORM ~= "windows" then -- because we can't delete the running executbale on windows
      common.rmrf(old_temporary_file)
    end
    log.action("Upgraded ppm to " .. release .. ".")
  else
    log.warning("aborting upgrade; remote executable is identical to current")
    common.rmrf(new_temporary_file)
  end
end

function ppm.get_bottle(name)
  local bottle = Bottle.new({ name = name })
  if not bottle:is_constructed() then return nil end
  return bottle
end

function ppm.bottle_add(name, version, ...)
  if not name:find("^[a-z0-9A-Z%-%._]+$") then error("invalid name for bottle, must be ^[a-z0-9A-Z%-%._]+$") end
  local arguments = { ... }
  if not version:find("^%d+") and version ~= "system" and version ~= "primary" then
    table.insert(arguments, 1, version)
    version = nil
  end
  local pragtical = ppm.get_pragtical(version or "primary") or error("can't find pragtical version " .. (version or "primary"))
  local addons, i = ppm.retrieve_installable_addons(pragtical, arguments)
  if #arguments >= i then error("invalid use of --") end
  Bottle.new({ pragtical = version and pragtical, name = name, addons = addons, config = CONFIG }):construct()
end

function ppm.bottle_dump(name, version, ...)
  local arguments = { ... }
  if not version:find("^%d+") and version ~= "system" and version ~= "primary" then
    table.insert(arguments, 1, version)
    version = nil
  end
  local pragtical = ppm.get_pragtical(version or "primary") or error("can't find pragtical version " .. (version or "primary"))
  local addons, i = ppm.retrieve_installable_addons(pragtical, arguments)
  if #arguments >= i then error("invalid use of --") end
  Bottle.new({ pragtical = version and pragtical, name = name, addons = addons, config = CONFIG, local_path = name }):construct(true)
end

function ppm.bottle_rm(name)
  Bottle.new({ name = name }):destruct()
end

function ppm.bottle_run(name, ...)
  (ppm.get_bottle(name) or error("can't find bottle " .. name)):run(...)
end

function ppm.bottle_list(name, ...)
  local named_folder = BOTTLEDIR .. PATHSEP .. "named"
  local bottles = common.map(system.stat(named_folder) and system.ls(named_folder) or {}, function(e) return Bottle.new({ name = e }) end)
  local result = { ["bottles"] = { } }
  local max_version = 0
  for i,bottle in ipairs(bottles) do
    table.insert(result.bottles, {
      name = bottle.name,
      local_path = bottle.local_path,
      pragtical = bottle.pragtical and bottle.pragtical.version or nil
    })
  end
  if JSON then
    io.stdout:write(json.encode(result) .. "\n")
  else
    if VERBOSE then
      for i, bottle in ipairs(result.bottles) do
        if i ~= 0 then print("---------------------------") end
        print("Name:       " .. bottle.name)
        print("Path:       " .. bottle.local_path)
        print("Version:    " .. (bottle.pragtical or "none"))
      end
    else
      print(get_table({ "Name", "Version", "Path" }, common.map(result.bottles, function(b) return { b.name, b.pragtical or "none", b.local_path } end)))
    end
  end
end

function ppm.bottle_purge()
  common.rmrf(BOTTLEDIR)
  installations.remove_tree(BOTTLEDIR)
  log.action("Purged " .. BOTTLEDIR .. ".", "green")
end

function ppm.cache_purge()
  for i, dir in ipairs({ TMPDIR, CACHEDIR }) do
    common.rmrf(dir)
    log.action("Purged " .. dir .. ".", "green")
  end
end

function ppm.purge()
  for i, dir in ipairs({ BOTTLEDIR, CONFIGDIR, TMPDIR, CACHEDIR }) do
    common.rmrf(dir)
    log.action("Purged " .. dir .. ".", "green")
  end
end

-- Base setup; initialize default repos if applicable, read them in. Determine Pragtical system binary if not specified, and pull in a list of all local pragtical's.
function ppm.setup()
  settings = { pragticals = {}, repositories = {}, installed = {}, version = VERSION }
  ppm.repo_init(ARGS[2] == "init" and #ARGS > 2 and (ARGS[3] ~= "none" and common.map(common.slice(ARGS, 3), function(url) return Repository.url(url) end) or {}) or nil)
  repositories, pragticals = {}, {}
  if system.stat(CONFIGDIR .. PATHSEP .. "settings.json") then settings = json.decode(common.read(CONFIGDIR .. PATHSEP .. "settings.json")) end
  installations.load()
  if REPOSITORY then
    for i, url in ipairs(type(REPOSITORY) == "table" and REPOSITORY or { REPOSITORY }) do
      table.insert(repositories, Repository.url(url):add(AUTO_PULL_REMOTES))
    end
  else
    repositories = common.map(settings.repositories or {}, function(url) local repo = Repository.url(url) repo:fetch_if_not_present():parse_manifest() return repo end)
  end
  pragticals = {}
  for i, pragtical in ipairs(settings.pragticals or {}) do
    table.insert(pragticals, Pragtical.new(nil, { version = pragtical.version, mod_version = pragtical.mod_version, binary_path = pragtical.binary_path, datadir_path = pragtical.datadir_path, files = pragtical.files, path = pragtical.path, tags = { "local" } }))
    if pragtical.primary then
      primary_pragtical = pragticals[#pragticals]
      table.insert(primary_pragtical.tags, "primary")
    end
  end

  if BINARY and not system.stat(BINARY) then error("can't find specified --binary") end
  if DATADIR and not system.stat(DATADIR) then error("can't find specified --datadir") end
  local pragtical_binary = BINARY or common.path("pragtical" .. get_executable_extension(PLATFORM))
  if pragtical_binary then
    local stat = system.stat(pragtical_binary)
    if not stat then error("can't find pragtical binary " .. pragtical_binary) end
    pragtical_binary = stat.symlink or pragtical_binary
    local system_pragtical = common.first(common.concat(common.flat_map(repositories, function(r) return r.pragticals end), pragticals), function(pragtical) return pragtical:get_binary_path() == pragtical_binary end)
    if not system_pragtical then
      system_pragtical = common.first(pragticals, function(e) return e.version == "system" end)

      local directory = common.dirname(pragtical_binary)
      local pragtical_datadirs = { DATADIR or "", directory .. PATHSEP .. "data", directory:find(PATHSEP .. "bin$") and common.dirname(directory) .. PATHSEP .. "share" .. PATHSEP .. "pragtical" or "", directory .. PATHSEP .. "data" }
      local pragtical_datadir = common.first(pragtical_datadirs, function(p) return p and system.stat(p) end)

      if not BINARY and not DATADIR and system_pragtical then error("can't find existing system pragtical (does " .. system_pragtical:get_binary_path() .. " exist? was it moved?); run `ppm purge`, or specify --binary and --datadir.") end
      local mod_version = MOD_VERSION
      if pragtical_datadir and (mod_version == "any" or not mod_version) then
        local path = pragtical_datadir .. PATHSEP .. "core" .. PATHSEP .. "start.lua"
        if system.stat(path) then
          mod_version = common.read(path):match("MOD_VERSION_MAJOR%s=%s(%d+)")
        end
      end
      local detected_pragtical = Pragtical.new(nil, { path = directory, datadir_path = pragtical_datadir, binary_path = { [DEFAULT_ARCH] = pragtical_binary }, mod_version = mod_version or LATEST_MOD_VERSION, version = "system", tags = { "system", "local" } })
      if not system_pragtical then
        system_pragtical = detected_pragtical
        table.insert(pragticals, system_pragtical)
      else
        pragticals = common.grep(pragticals, function(e) return e ~= system_pragtical end)
        system_pragtical = detected_pragtical
        table.insert(pragticals, system_pragtical)
      end
    else
      if DATADIR then system_pragtical.datadir_path = DATADIR end
      if MOD_VERSION then system_pragtical.mod_version = MOD_VERSION end
      table.insert(system_pragtical.tags, "system")
    end
    system_bottle = Bottle.new({ pragtical = system_pragtical, is_system = true })
    if not primary_pragtical then
      primary_pragtical = system_pragtical
      table.insert(system_pragtical.tags, "primary")
    end
  else
    system_bottle = Bottle.new({ pragtical = Pragtical.new(nil, { mod_version = MOD_VERSION or LATEST_MOD_VERSION, datadir_path = DATADIR, version = "system", tags = { "system", "local" } }), is_system = true })
  end
  if not system_bottle then system_bottle = Bottle.new({ is_system = true }) end
  if not primary_pragtical then primary_pragtical = pragticals[1] end
end

-- A batch has one published manifest. Each target can use either payload slot.
local function batch_path(token)
  assert(type(token) == "string" and #token == 64 and token:match("^%x+$"), "invalid pending batch")
  local root = USERDIR .. PATHSEP .. "ppm-updates"
  local dir = root .. PATHSEP .. token
  for _, path in ipairs { root, dir } do
    local stat = system.stat(path)
    assert(not stat or not stat.symlink, "linked staging directory: " .. path)
  end
  return dir
end

local function load_batch(dir)
  local plan = json.decode(common.read(dir .. "/plan.json"))
  assert(plan.schema == 2 or (plan.schema == 1 and (plan.slot == "a" or plan.slot == "b")), "invalid pending manifest")
  assert(plan.config == installations.key(CONFIGDIR), "pending batch uses a different ppm configuration")
  for rel, target in pairs(plan.targets) do
    if plan.schema == 1 then target.slot = plan.slot end
    assert(target.slot == "a" or target.slot == "b", "invalid pending payload slot")
    assert(relative_addon(USERDIR .. PATHSEP .. rel) == rel, "invalid pending target")
    local parent = system.stat(common.dirname(USERDIR .. "/" .. rel))
    assert(not parent or not parent.symlink, "linked addon directory: " .. rel)
  end
  plan.schema, plan.slot = 2, nil
  for name in pairs(plan.metadata) do
    assert(name == "settings.json" or name == "installations.json", "invalid pending metadata")
  end
  return plan
end

-- The stage response and a fresh listing use the same pending row markers.
local function pending_actions(plan)
  if plan.selection then
    local pending = {}
    if plan.selection.all then pending["upgrade:*"] = "upgrade" end
    for id in pairs(plan.selection.excluded) do pending["except:" .. id] = true end
    for id, pick in pairs(plan.selection.addons) do
      pending[pick.action == "install" and ("install:" .. pick.arg) or ("user:" .. id)] = pick.action
    end
    return pending
  end
  local ledger = plan.metadata["installations.json"]
  local records = ledger and json.decode(ledger.after).installations or {}
  local pending, reinstalls = {}, {}
  for _, request in ipairs(plan.requests) do
    if request.action == "reinstall" then
      for _, arg in ipairs(request.args) do reinstalls[arg:match("^[^:]+")] = true end
    end
  end
  for rel, target in pairs(plan.targets) do
    local key = installations.key(USERDIR .. "/" .. rel)
    local record = records[key]
    if target.before then
      pending[key] = not target.after and "uninstall" or (record and reinstalls[record.id] and "reinstall" or "upgrade")
    elseif target.after and record then
      local prefix = record.type .. ":" .. record.id .. ":" .. record.version .. ":"
      pending[prefix .. "catalog:" .. record.repository] = "install"
      if record.source_repository then pending[prefix .. "source:" .. record.source_repository] = "install" end
    end
  end
  return pending
end

function ppm.addon_list(type, id, filters)
  local pending
  if filters.pending then
    local dir = batch_path(filters.pending)
    if system.stat(dir .. "/plan.json") and not system.stat(dir .. "/committed") then
      pending = pending_actions(load_batch(dir))
    end
  end
  print_addon_info(type, common.grep(system_bottle:all_addons(), function(p) return (not type or p.type == type) and (not id or p.id:find(id)) end), filters, pending)
end

local function check_batch(plan, mode)
  if mode ~= "append" then
    for rel, target in pairs(plan.targets) do
      assert(digest(USERDIR .. "/" .. rel, 0, mode == "apply") == target.before, "addon changed since staging: " .. rel)
    end
  end
  for name, changes in pairs(plan.metadata) do
    local path = CONFIGDIR .. "/" .. name
    assert((system.stat(path) and common.read(path) or false) == changes.before,
      "ppm configuration changed since staging: " .. name)
  end
end

local function validate_request(action, args)
  assert(action == "upgrade" or action == "install" or action == "uninstall" or action == "reinstall",
    "invalid stage action")
  assert(action == "upgrade" and #args == 0 or action ~= "upgrade" and #args > 0, "invalid stage arguments")
  for _, arg in ipairs(args) do
    local id = arg:match("^([%w_%-]+)") or ""
    assert((arg == id or arg:match("^[%w_%-]+:[%w_.%-]+$")) and id ~= "" and
      id:lower() ~= "pragtical" and id:lower() ~= "plugin_manager", "cannot stage " .. arg)
  end
end

-- Editing the desired result needs neither a catalog nor a live installation scan.
function ppm.queue(token, action, ...)
  local args, fresh = { ... }, token == "new"
  if action == "undo" then assert(not fresh and #args == 1, "expected one queued addon") end
  validate_request((action == "undo" or (action == "upgrade" and #args > 0)) and "install" or action, args)
  if fresh then token = system.hash(tostring({}) .. tostring(system.time()) .. USERDIR) end
  local dir = batch_path(token)
  local plan
  if fresh then
    common.mkdirp(common.dirname(dir))
    system.mkdir(dir)
    plan = { schema = 2, config = installations.key(CONFIGDIR), selection = { addons = {}, excluded = {} } }
  else
    assert(not system.stat(dir .. "/applying") and not system.stat(dir .. "/committed"), "batch already claimed")
    plan = load_batch(dir)
    if not plan.selection and action == "undo" then return ppm.undo_pending(token, args[1]) end
    assert(plan.selection, "Apply or cancel the previously staged batch before queuing new changes")
    assert(plan.selection.all or next(plan.selection.addons), "batch is empty; refresh before queuing another change")
  end
  local selection = plan.selection
  local before = not fresh and installations.signature(selection)
  if action == "upgrade" and #args == 0 then
    selection.all, selection.excluded = true, {}
  else
    for _, arg in ipairs(args) do
      local id = arg:match("^[^:]+")
      if action == "undo" then
        assert(selection.addons[id] or selection.all, id .. " is not queued")
        selection.addons[id] = nil
        if selection.all then selection.excluded[id] = true end
      else
        selection.addons[id] = { action = action, arg = arg }
      end
    end
  end
  if fresh or before ~= installations.signature(selection) then
    -- A changed selection supersedes any prepared plan from a locked restart.
    plan.prepared, plan.targets, plan.metadata, plan.requests, plan.meta = false, {}, {}, {}, {}
    installations.atomic_write(dir .. "/plan.json", json.encode(plan))
  end
  local empty = not selection.all and not next(selection.addons)
  if JSON then print(json.encode({ token = token, empty = empty, pending = pending_actions(plan) }))
  else print(token) end
end

-- Edit only the published plan. Unreferenced payloads are reclaimed with the
-- slot; a crash before publication leaves the previous batch fully usable.
function ppm.undo_pending(token, id, ...)
  assert(type(id) == "string" and id:match("^[%w_%-]+$") and select("#", ...) == 0, "expected one addon id")
  local dir = batch_path(token)
  assert(not system.stat(dir .. "/applying") and not system.stat(dir .. "/committed"), "batch already claimed")
  local plan = load_batch(dir)
  assert(not plan.selection, "Use queue undo to edit a startup selection")
  local ledger = plan.metadata["installations.json"]
  local before = ledger and ledger.before and json.decode(ledger.before).installations or {}
  local after = ledger and json.decode(ledger.after) or { installations = {} }
  local config = plan.metadata["settings.json"]
  local old_settings = config and config.before and json.decode(config.before)
  local previous = old_settings and old_settings.installed or {}
  local nodes, names = {}, {}
  for rel, target in pairs(plan.targets) do
    local key = installations.key(USERDIR .. "/" .. rel)
    local old, new = before[key], after.installations[key]
    local record = target.after and new or old
    local name = target.id or (record and record.id)
    assert(name and not nodes[name], "cannot safely edit ambiguous staged target " .. rel)
    local metadata = record and record.metadata or {}
    nodes[name] = { target = target, key = key, rel = rel, old = old, new = new, uninstall = not target.after,
      deps = metadata.dependencies or target.dependencies or {}, needs = {}, orphans = {} }
    for _, alias in ipairs(common.concat({ name }, metadata.provides or {}, metadata.replaces or {})) do
      names[alias] = names[alias] or {}
      names[alias][name] = true
    end
  end
  assert(nodes[id], id .. " is not queued")
  for name, meta in pairs(plan.meta or {}) do
    nodes[name] = { deps = meta.dependencies, uninstall = meta.uninstall, needs = {}, orphans = {} }
    names[name] = { [name] = true }
  end
  -- Installs need their missing dependencies. Removing a dependency requires
  -- removing its consumers; orphan cleanup is conditional on all of them going.
  for name, node in pairs(nodes) do
    for dep, spec in pairs(node.deps) do
      for child in pairs(names[dep] or {}) do
        local other = nodes[child]
        if node.uninstall and other.uninstall then
          if not spec.optional then other.needs[name] = true end
          node.orphans[child] = true
        elseif not node.uninstall and not other.uninstall then
          local old = other.target and other.target.before and other.old
          if not old or not match_version(old.version, spec.version) or (old.id ~= dep
            and not common.first(old.metadata.provides or {}, dep) and not common.first(old.metadata.replaces or {}, dep)) then
            node.needs[child] = true
          end
        end
      end
    end
  end
  local function retained()
    local keep = {}
    local function visit(name)
      if keep[name] then return end
      keep[name] = true
      for child in pairs(nodes[name].needs) do visit(child) end
    end
    for _, request in ipairs(plan.requests) do
      if request.action == "upgrade" then
        for name, node in pairs(nodes) do
          local upgraded = request.upgrades and request.upgrades[name]
            or (not request.upgrades and node.target and node.target.before and node.target.after)
          if upgraded and not (request.excluded and request.excluded[name]) then visit(name) end
        end
      else
        for _, arg in ipairs(request.args) do
          local root = arg:match("^[^:]+")
          assert(plan.meta or names[root], "older batch lacks dependencies for " .. root .. "; cancel and requeue to edit it")
          for name in pairs(names[root] or {}) do visit(name) end
        end
      end
    end
    local changed
    repeat
      changed = false
      for name, node in pairs(nodes) do
        if keep[name] then
          for child in pairs(node.orphans) do
            if not keep[child] and not common.first(previous, child) then
              local orphan = true
              for user in pairs(nodes[child].needs) do if not keep[user] then orphan = false; break end end
              if orphan then visit(child); changed = true end
            end
          end
        end
      end
    until not changed
    return keep
  end
  local original = retained()
  assert(original[id], "cannot determine which request queued " .. id .. "; cancel the batch to remove it")
  for i = #plan.requests, 1, -1 do
    local request = plan.requests[i]
    if request.action == "upgrade" then
      request.excluded = request.excluded or {}
      request.excluded[id] = true
    else
      request.args = common.grep(request.args, function(arg) return arg:match("^[^:]+") ~= id end)
      if #request.args == 0 then table.remove(plan.requests, i) end
    end
  end
  local keep, removed = retained(), {}
  assert(not keep[id], "Cannot unqueue " .. id .. ": another queued change requires it. Undo the dependent change first.")
  for name in pairs(original) do
    local node = nodes[name]
    if not keep[name] and node.target then
      plan.targets[node.rel], removed[name] = nil, true
      after.installations[node.key] = node.old
    elseif not keep[name] and plan.meta then
      plan.meta[name] = nil
    end
  end
  -- Restoring an old version must not reintroduce a requirement that a
  -- different, still-queued uninstall or upgrade would now break.
  for name in pairs(removed) do
    local old = nodes[name].old
    for dep, spec in pairs(old and old.metadata.dependencies or {}) do
      for provider in pairs(names[dep] or {}) do
        local node = nodes[provider]
        if not removed[provider] and not spec.optional and node.old and match_version(node.old.version, spec.version) then
          assert(node.new and match_version(node.new.version, spec.version),
            "Cannot unqueue " .. name .. ": the installed version requires " .. dep .. ". Undo its pending change first.")
        end
      end
    end
  end
  if ledger then
    if next(plan.targets) then ledger.after = json.encode(after) else plan.metadata["installations.json"] = nil end
  end
  if config then
    local settings = json.decode(config.after)
    settings.installed = common.grep(settings.installed, function(name) return not removed[name] end)
    for _, name in ipairs(previous) do
      if removed[name] then table.insert(settings.installed, name) end
    end
    if #settings.installed == #previous and #common.intersection(settings.installed, previous) == #previous then
      settings.installed = previous
    end
    if old_settings and installations.signature(settings) == installations.signature(old_settings) then
      plan.metadata["settings.json"] = nil
    else config.after = json.encode(settings) end
  end
  installations.atomic_write(dir .. "/plan.json", json.encode(plan))
  local empty = not next(plan.targets) and not next(plan.metadata)
  if JSON then print(json.encode({ token = token, empty = empty, removed = common.canonical_order(removed) }))
  else print(token) end
end

-- Resolve all requests against one overlay and publish only the complete result.
local function prepare_batch(dir, plan, requests)
  plan.meta = plan.meta or {}
  stage = { dir = dir, targets = plan.targets, meta = plan.meta,
    requested = {}, write_slots = {}, changed = {} }
  -- Write replacements into the other slot, never over a published payload.
  for rel, target in pairs(plan.targets) do stage.write_slots[rel] = target.slot == "a" and "b" or "a" end
  local empty
  local ok, err = pcall(function()
    local config, ledger = plan.metadata["settings.json"], plan.metadata["installations.json"]
    if config then settings = json.decode(config.after) end
    if ledger then installations.records = json.decode(ledger.after).installations end
    for _, request in ipairs(requests) do
      local action, args = request.action, request.args
      validate_request(action, args)
      stage.request, stage.requested = request, {}
      for _, arg in ipairs(args) do stage.requested[arg:match("^[^:]+")] = true end
      plan.requests[#plan.requests + 1] = request
      if action == "upgrade" then request.upgrades = {}; ppm.addon_upgrade(request.excluded)
      elseif action == "install" then ppm.install(nil, table.unpack(args))
      elseif action == "uninstall" then ppm.addon_uninstall(nil, table.unpack(args))
      else ppm.addon_reinstall(nil, table.unpack(args)) end
    end
    for rel in pairs(stage.changed) do
      local target = plan.targets[rel]
      target.after = digest(dir .. "/" .. target.slot .. "/" .. rel)
      local pick = plan.selection and plan.selection.addons[target.id]
      assert(not (pick and pick.action == "uninstall" and target.after),
        "Cannot uninstall " .. target.id .. ": another queued plugin requires it")
    end
    for name, value in pairs({
      ["settings.json"] = stage.save_settings and settings,
      ["installations.json"] = stage.save_records and { schema_version = 1, installations = installations.records }
    }) do
      local path = CONFIGDIR .. "/" .. name
      local changes = plan.metadata[name] or { before = system.stat(path) and common.read(path) or false }
      changes.after = json.encode(value)
      plan.metadata[name] = changes
    end
    empty = not next(plan.targets) and not next(plan.metadata)
    if plan.selection then plan.prepared = true end
    installations.atomic_write(dir .. "/plan.json", json.encode(plan))
  end)
  if not ok then
    for rel in pairs(stage.changed) do common.rmrf(dir .. "/" .. plan.targets[rel].slot .. "/" .. rel) end
    stage = nil
    error(err, 0)
  end
  stage = nil
  return empty
end

function ppm.stage(token, action, ...)
  local args, fresh = { ... }, token == "new"
  validate_request(action, args)
  if fresh then token = system.hash(tostring({}) .. tostring(system.time()) .. USERDIR) end
  local dir = batch_path(token)
  local plan
  if fresh then
    common.mkdirp(common.dirname(dir))
    system.mkdir(dir)
    plan = { schema = 2, config = installations.key(CONFIGDIR), targets = {}, metadata = {}, requests = {}, meta = {} }
  else
    assert(not system.stat(dir .. "/applying") and not system.stat(dir .. "/committed"), "batch already claimed")
    plan = load_batch(dir)
    assert(not plan.selection, "Use queue to edit a startup selection")
    assert(next(plan.targets) or next(plan.metadata), "batch is empty; refresh before queuing another change")
    check_batch(plan, "append")
  end
  local ok, empty = pcall(prepare_batch, dir, plan, { { action = action, args = args } })
  if not ok then
    if fresh then common.rmrf(dir) end
    error(empty, 0)
  end
  if JSON then print(json.encode({ token = token, empty = empty, pending = pending_actions(plan) })) else print(token) end
end

local function move(from, to)
  common.mkdirp(common.dirname(to))
  assert(not system.stat(to), "pending destination occupied: " .. to)
  if PLATFORM == "windows" then system.replace_file(from, to, false)
  else assert(common.file_rename(from, to)) end
end

function ppm.apply_pending(token, discard, configure_network)
  local dir = batch_path(token)
  -- Delete the commit marker last, even if cleanup has to be retried.
  local function retire()
    for _, name in ipairs(system.ls(dir)) do
      if name ~= "committed" then common.rmrf(dir .. "/" .. name) end
    end
    assert(common.file_remove(dir .. "/committed"))
    system.rmdir(dir)
  end
  if system.stat(dir .. "/committed") then retire(); return end
  local plan = load_batch(dir)
  if not discard and plan.selection and not plan.prepared then
    assert(not system.stat(dir .. "/applying"), "cannot prepare an interrupted apply")
    -- Only the first attempt needs repositories. A lock retry uses the saved files.
    local selection = plan.selection
    local ok, err = pcall(function()
      assert(not SYMLINK and not POST and not REINSTALL, "unsupported staging option")
      local groups = { install = {}, uninstall = {}, reinstall = {} }
      local excluded = common.merge({}, selection.excluded)
      for _, id in ipairs(common.canonical_order(selection.addons)) do
        local pick = selection.addons[id]
        local action = pick.action == "upgrade" and "install" or pick.action
        validate_request(action, { pick.arg })
        assert(id == pick.arg:match("^[^:]+"), "invalid queued addon")
        table.insert(groups[action], pick.arg)
        excluded[id] = true
      end
      if not selection.all and #groups.install == 0 and #groups.reinstall == 0 then NO_NETWORK = true end
      log.progress_action("Preparing queued plugin changes...")
      configure_network()
      ppm.setup()
      if selection.all then ppm.update_addon_repositories() end
      local requests = {}
      for _, action in ipairs { "uninstall", "upgrade", "install", "reinstall" } do
        if action == "upgrade" then
          if selection.all then table.insert(requests, { action = action, args = {}, excluded = excluded }) end
        elseif #groups[action] > 0 then
          table.insert(requests, { action = action, args = groups[action] })
        end
      end
      prepare_batch(dir, plan, requests)
    end)
    if not ok then error({ code = "prepare_failed", message = type(err) == "table" and err.message or tostring(err) }, 0) end
  end
  local paths = common.canonical_order(plan.targets)
  local marker = dir .. "/applying"
  -- A backup exists only if the original rename succeeded. The staged file
  -- disappears only after its rename succeeds. Both survive process death.
  local function rollback()
    for name, changes in pairs(plan.metadata) do
      local path = CONFIGDIR .. "/" .. name
      local current = system.stat(path) and common.read(path) or false
      if current ~= changes.before then
        assert(current == changes.after, "metadata changed during recovery: " .. name)
        if changes.before then installations.atomic_write(path, changes.before) else assert(common.file_remove(path)) end
      end
    end
    for i = #paths, 1, -1 do
      local rel = paths[i]
      local target = plan.targets[rel]
      local live, saved, new = USERDIR .. "/" .. rel, dir .. "/old/" .. rel, dir .. "/" .. target.slot .. "/" .. rel
      if target.after and not system.stat(new) then
        assert(digest(live) == target.after, "cannot recover changed target: " .. rel)
        move(live, new)
      end
      if system.stat(saved) then move(saved, live) end
    end
    check_batch(plan)
    assert(common.file_remove(marker))
  end
  if system.stat(marker) then
    assert(not discard, "cannot discard an interrupted apply")
    rollback()
  end
  if discard then common.rmrf(dir); return end
  check_batch(plan, "apply")
  for _, rel in ipairs(paths) do
    local target = plan.targets[rel]
    assert(digest(dir .. "/" .. target.slot .. "/" .. rel) == target.after, "damaged staged addon: " .. rel)
  end
  installations.atomic_write(marker, "applying")
  local ok, err = pcall(function()
    for i, rel in ipairs(paths) do
      local target, live = plan.targets[rel], USERDIR .. "/" .. rel
      if JSON and PROGRESS then
        local fraction = math.floor(1000 * (i - 1) / #paths) / 1000
        io.stdout:write(json.encode({ progress = { label = "Applying " .. rel, percent = fraction } }) .. "\n")
        io.stdout:flush()
      end
      if target.before then
        local backup = dir .. "/old/" .. rel
        move(live, backup)
        assert(digest(backup) == target.before, "addon changed during apply: " .. rel)
      end
      if target.after then move(dir .. "/" .. target.slot .. "/" .. rel, live) end
    end
    for name, changes in pairs(plan.metadata) do installations.atomic_write(CONFIGDIR .. "/" .. name, changes.after) end
    assert(common.file_rename(marker, dir .. "/committed"))
  end)
  if not ok then rollback(); error(err, 0) end
  retire()
end

function ppm.command(ARGS)
  if not ARGS[2]:find("%S") then return
  elseif ARGS[2] == "init" then return
  elseif ARGS[2] == "repo" and ARGS[3] == "add" then ppm.repo_add(table.unpack(common.slice(ARGS, 4)))
  elseif ARGS[2] == "repo" and ARGS[3] == "rm" then ppm.repo_rm(table.unpack(common.slice(ARGS, 4)))
  elseif ARGS[2] == "add" then ppm.repo_add(table.unpack(common.slice(ARGS, 3)))
  elseif ARGS[2] == "rm" then ppm.repo_rm(table.unpack(common.slice(ARGS, 3)))
  elseif ARGS[2] == "update" then ppm.update(table.unpack(common.slice(ARGS, 3)))
  elseif ARGS[2] == "repo" and ARGS[3] == "update" then ppm.repo_update(table.unpack(common.slice(ARGS, 4)))
  elseif ARGS[2] == "repo" and (#ARGS == 2 or ARGS[3] == "list") then return ppm.repo_list()
  elseif ARGS[2] == "apply" then return ppm.apply(table.unpack(common.slice(ARGS, 3)))
  elseif (ARGS[2] == "plugin" or ARGS[2] == "color" or ARGS[2] == "library" or ARGS[2] == "font") and ARGS[3] == "install" then ppm.install(ARGS[2], table.unpack(common.slice(ARGS, 4)))
  elseif (ARGS[2] == "plugin" or ARGS[2] == "color" or ARGS[2] == "library" or ARGS[2] == "font") and ARGS[3] == "uninstall" then ppm.addon_uninstall(ARGS[2], table.unpack(common.slice(ARGS, 4)))
  elseif (ARGS[2] == "plugin" or ARGS[2] == "color" or ARGS[2] == "library" or ARGS[2] == "font") and ARGS[3] == "reinstall" then ppm.addon_reinstall(ARGS[2], table.unpack(common.slice(ARGS, 4)))
  elseif (ARGS[2] == "plugin" or ARGS[2] == "color" or ARGS[2] == "library" or ARGS[2] == "font") and (#ARGS == 2 or ARGS[3] == "list") then return ppm.addon_list(ARGS[2], ARGS[4], ARGS)
  elseif ARGS[2] == "upgrade" then return ppm.addon_upgrade()
  elseif ARGS[2] == "install" then ppm.install(nil, table.unpack(common.slice(ARGS, 3)))
  elseif ARGS[2] == "unstub" then return ppm.unstub(nil, table.unpack(common.slice(ARGS, 3)))
  elseif ARGS[2] == "uninstall" then ppm.addon_uninstall(nil, table.unpack(common.slice(ARGS, 3)))
  elseif ARGS[2] == "reinstall" then ppm.addon_reinstall(nil, table.unpack(common.slice(ARGS, 3)))
  elseif ARGS[2] == "describe" then ppm.describe(nil, table.unpack(common.slice(ARGS, 3)))
  elseif ARGS[2] == "list" then return ppm.addon_list(nil, ARGS[3], ARGS)
  elseif ARGS[2] == "pragtical" and (#ARGS == 2 or ARGS[3] == "list") then return ppm.pragtical_list(table.unpack(common.slice(ARGS, 4)))
  elseif ARGS[2] == "pragtical" and ARGS[3] == "uninstall" then return ppm.pragtical_uninstall(table.unpack(common.slice(ARGS, 4)))
  elseif ARGS[2] == "pragtical" and ARGS[3] == "install" then return ppm.pragtical_install(table.unpack(common.slice(ARGS, 4)))
  elseif ARGS[2] == "pragtical" and ARGS[3] == "switch" then return ppm.pragtical_switch(table.unpack(common.slice(ARGS, 4)))
  elseif ARGS[2] == "pragtical" and ARGS[3] == "run" then return ppm.pragtical_run(table.unpack(common.slice(ARGS, 4)))
  elseif ARGS[2] == "pragtical" and ARGS[3] == "add" then return ppm.pragtical_add(table.unpack(common.slice(ARGS, 4)))
  elseif ARGS[2] == "pragtical" and ARGS[3] == "rm" then return ppm.pragtical_rm(table.unpack(common.slice(ARGS, 4)))
  elseif ARGS[2] == "pragtical" and ARGS[3] == "upgrade" then return ppm.pragtical_upgrade(table.unpack(common.slice(ARGS, 4)))
  elseif ARGS[2] == "pragtical" then error("unknown pragtical command: " .. ARGS[3])
  elseif ARGS[2] == "bottle" and ARGS[3] == "add" then return ppm.bottle_add(table.unpack(common.slice(ARGS, 4)))
  elseif ARGS[2] == "bottle" and ARGS[3] == "rm" then return ppm.bottle_rm(table.unpack(common.slice(ARGS, 4)))
  elseif ARGS[2] == "bottle" and ARGS[3] == "run" then return ppm.bottle_run(table.unpack(common.slice(ARGS, 4)))
  elseif ARGS[2] == "bottle" and ARGS[3] == "list" then return ppm.bottle_list(table.unpack(common.slice(ARGS, 4)))
  elseif ARGS[2] == "bottle" and ARGS[3] == "dump" then return ppm.bottle_dump(table.unpack(common.slice(ARGS, 4)))
  elseif ARGS[2] == "bottle" and ARGS[3] == "purge" then return ppm.bottle_purge(common.slice(ARGS, 4))
  elseif ARGS[2] == "cache" and ARGS[3] == "purge" then return ppm.cache_purge(common.slice(ARGS, 4))
  elseif ARGS[2] == "dump" then return ppm.bottle_dump(table.unpack(common.slice(ARGS, 3)))
  elseif ARGS[2] == "run" then return ppm.pragtical_run(table.unpack(common.slice(ARGS, 3)))
  elseif ARGS[2] == "switch" then return ppm.pragtical_switch(table.unpack(common.slice(ARGS, 3)))
  elseif ARGS[2] == "purge" then ppm.purge()
  else return false end
  return true
end

function ppm.run(ARGS)
  local result = ppm.command(ARGS)
  if result == false then
    error("unknown command: " .. ARGS[2])
  elseif result == true and JSON then
    io.stdout:write(json.encode({ actions = actions, warnings = warnings }))
  elseif type(result) == "function" then
    return result
  end
end


local status = 0
local function error_handler(err)
  local code
  if type(err) == "table" then code, err = err.code, err.message end
  local s, e
  if err then s, e = err:find("%:%d+") end
  local message = e and err:sub(e + 3) or err
  if JSON then
    if VERBOSE then
      io.stderr:write(json.encode({ error = err, code = code, actions = actions, warnings = warnings, traceback = debug.traceback(nil, 2) }) .. "\n")
    else
      io.stderr:write(json.encode({ error = message or err, code = code, actions = actions, warnings = warnings }) .. "\n")
    end
  else
    if err then io.stderr:write(colorize((not VERBOSE and message or err) .. "\n", "red")) end
    if VERBOSE then io.stderr:write(debug.traceback(nil, 2) .. "\n") end
  end
  io.stderr:flush()
  status = -1
end
local function lock_warning()
  log.warning("waiting for ppm global lock to be released (only one instance of ppm can be run at once)")
end


xpcall(function()
  rawset(_G, "ARGS", ARGV)
  ARGS = common.args(ARGS, {
    json = "flag", userdir = "string", cachedir = "string", configdir = "string", version = "flag", verbose = "flag",
    quiet = "flag", version = "flag", ["mod-version"] = "string", remotes = "flag", help = "flag", tmpdir = "string",
    ["ssl-certs"] = "string", force = "flag", arch = "array", ["assume-yes"] = "flag", bottledir = "string",
    ["no-install-optional"] = "flag", datadir = "string", binary = "string", trace = "flag", progress = "flag",
    symlink = "flag", reinstall = "flag", ["no-color"] = "flag", config = "string", table = "string", header = "string",
    repository = "string", ephemeral = "flag", mask = "array", raw = "string", plugin = "array", ["no-network"] = "flag",
    ["no-git"] = "flag", update = "flag", pending = "string",
    -- filtration flags
    author = "array", tag = "array", stub = "array", dependency = "array", status = "array",
    type = "array", name = "array"
  })
  if ARGS["version"] then
    io.stdout:write(ARGS.json and json.encode({ version = VERSION }) or (VERSION .. "\n"))
    return 0
  end
  if ARGS["help"] or #ARGS == 1 or ARGS[2] == "help" then
    io.stdout:write([[
Usage: ppm COMMAND [...ARGUMENTS] [--json] [--userdir=directory]
  [--cachedir=directory] [--quiet] [--version] [--help] [--remotes]
  [--ssl-certs=directory/file] [--force] [--arch=]] .. DEFAULT_ARCH .. [[]
  [--assume-yes] [--no-install-optional] [--verbose] [--mod-version=3]
  [--datadir=directory] [--binary=path] [--symlink] [--post] [--reinstall]
  [--no-color] [--table=...] [--plugin=file/url] [--tmpdir=directory] [--configdir=directory]

PPM is a package manager for `pragtical`, written in C (and packed-in lua).

It's designed to install packages from our central github repository (and
affiliated repositories), directly into your pragtical user directory. It can
be called independently, or from the pragtical `plugin_manager` addon.

PPM will always use
]] .. DEFAULT_REPO_URL .. [[

as its base repository, if none are present, and the cache directory
doesn't exist, but others can be added, and this base one can be removed.

It has the following commands:

  ppm init [repo 1] [repo 2] [...]         Implicitly called before all commands
                                           if necessary, but can be called
                                           independently to save time later, or
                                           to set things up differently.

                                           Adds the built in repository to your
                                           repository list, and all `remotes`.

                                           If repo 1 ... is specified, uses that
                                           list of repositories as the base instead.

                                           If "none" is specified, initializes
                                           an empty repository list.

  ppm repo list                            List all extant repos.
  ppm [repo] add <repository remote>       Add a source repository.
    [...<repository remote>]
  ppm [repo] rm <repository remote>        Remove a source repository.
    [...<repository remote>]
  ppm [repo] update [<repository remote>]  Update all/the specified repos.
    [...<repository remote>]
  ppm [plugin|library|color] install       Install specific addons.
    <addon id>[:<version>]                 If installed, upgrades.
    [...<addon id>:<version>]
  ppm [plugin|library|color] uninstall     Uninstall the specific addon.
    <addon id> [...<addon id>]
  ppm [plugin|library|color] reinstall     Uninstall and installs the specific addon.
   <addon id> [...<addon id>]

  ppm [plugin|library|color] list          List all/associated addons.
   <remote> [...<remote>]

  ppm upgrade                              Upgrades all installed addons
                                           to new version if applicable.
  ppm queue new|<token> install|reinstall|uninstall <addon> [...]  Save a selection without fetching anything.
  ppm queue new|<token> upgrade [<addon> ...]   Queue selected upgrades, or check and upgrade all at startup.
  ppm queue <token> undo <addon>           Remove a selection without resolving dependencies.
  ppm stage new|<token> install|reinstall|uninstall <addon> [...]
  ppm stage new|<token> upgrade            Prepare a startup batch without changing live addons.
  ppm stage <token> undo <addon>           Withdraw a queued addon without changing live files.
  ppm apply-pending <token>                Prepare if needed, then apply with rollback on failure.
  ppm discard-pending <token>              Cancel a batch that is not being applied.
  ppm self-upgrade [version]               Upgrades ppm to a new version,
                                           if applicable. Defaults to
                                           latest.
  ppm [pragtical] install <version>          Installs pragtical. Infers the
    [binary] [datadir]                     paths on your system if not
                                           supplied. Automatically
                                           switches to be your system default
                                           if path auto inferred.
  ppm pragtical add <version> <path>         Adds a local version of pragtical to
                                           the managed list, allowing it to be
                                           easily bottled.
  ppm pragtical rm <path>                    Removes a local version of pragtical
                                           from the managed list.
  ppm [pragtical] switch <version> [<path>]  Sets the active version of pragtical
                                           to be the specified version. Auto-detects
                                           current install of pragtical; if none found
                                           path can be specified.
  ppm pragtical list [name pattern]          Lists all installed versions of
     [...filters]                          pragtical. Can specify the flags listed
                                           in the filtering section.
  ppm run <version> [...addons]            Sets up a "bottle" to run the specified
                                           pragtical version, with the specified addons
                                           and then opens it.
  ppm describe [bottle]                    Describes the bottle specified in the form
                                           of a list of commands, that allow someone
                                           else to run your configuration.

  ppm purge                                Completely purge all state for PPM.
  ppm bottle purge                         Purges all bottles.
  ppm -                                    Read these commands from stdin in
                                           an interactive print-eval loop.
  ppm help                                 Displays this help text.


Flags have the following effects:

  --json                   Performs all communication in JSON.
  --userdir=directory      Sets the pragtical userdir manually.
                           If omitted, uses the normal pragtical logic.
  --cachedir=directory     Sets the directory to store all repositories.
  --configdir=directory    Sets the directory where we store ppm configuration data.
  --tmpdir=directory       During install, sets the staging area.
  --datadir=directory      Sets the data directory where core addons are located
                           for the system pragtical.
  --bottledir=directory    Sets the directory where bottles are stored.
  --binary=path            Sets the pragtical binary path for the system pragtical.
  --verbose                Spits out more information, including intermediate
                            steps to install and whatnot.
  --quiet                  Outputs nothing but explicit responses.
  --mod-version=version    Sets the mod version of pragtical to install addons.
                           Can be set to "any", which will retrieve the latest
                           specified, and will add
                           `config.skip_plugins_version = true` to a bottle.
  --version                Returns version information.
  --help                   Displays this help text.
  --ssl-certs              Sets the SSL certificate store. Can be a directory,
                           or path to a certificate bundle.
  --arch=architecture      Sets the architecture (default: ]] .. DEFAULT_ARCH .. [[).
  --assume-yes             Ignores any prompts, and automatically answers yes
                           to all.
  --no-install-optional    On install, anything marked as optional
                           won't prompt.
  --trace                  Dumps to stderr useful debugging information, in
                           particular information relating to SSL connections,
                           and other network activity.
  --progress               For JSON mode, lines of progress as JSON objects.
                           By default, JSON does not emit progress lines.
  --[no-]symlink           Use symlinks where possible when installing modules.
                           If a repository contains a file of the same name as a
                           `files` download in the primary directory, will also
                           symlink that, rather than downloading.
  --reinstall              Ignores that things may be the same, and attempts
                           to reinstall all modules.
  --no-color               Suppresses ANSI escape sequences that are emitted
                           when connected over a TTY.
  --config=string          When used with `run`, applies the literal supplied
                           config.
  --table                  Outputs things a markdown table, specify the columns
                           you'd like.
  --raw                    Outputs things in a raw format, separated by tabs
                           and newlines; specify the columns you'd like.
  --repository             For the duration of this command, do not load default
                           repositories, simply act as if the only repositories
                           are those specified in this option.
  --ephemeral              Designates a bottle as 'ephemeral', meaning that it
                           is fully cleaned up when ppm exits. Multiple ephemeral
                           bottles will also execute independently of one another
                           even if they share plugins.
  --plugin                 Loads the specified plugin as part of ppm. Used
                           for customizing ppm for various tasks. Can be
                           specified as a remote URL. By default, will always
                           load all the plugins specified in $HOME/.config/ppm/plugins.
  --update                 Forces an update of all repositories involved in the command
                           you're running.

The following flags are useful when listing addons, or generating the addon
table. Putting a ! infront of the string will invert the filter. Multiple
filters of the same type can be specified to create an OR relationship.
Multiple values can be separated by commas to create an AND relationship.

  --author=author          Only display addons by the specified author.
  --tag=tag                Only display addons with the specified tag.
  --stub=git/file/false    Only display the specified stubs.
  --dependency=dep         Only display addons that have a dependency on the
                           specified addon.
  --status=status          Only display addons that have the specified status.
  --type=type              Only display addons on the specified type.
  --name=name              Only display addons that have a name which matches the
                           specified filter.

There also several flags which are classified as "risky", and are never enabled
in any circumstance unless explicitly supplied.

  --force                  Ignores checksum inconsistencies.
  --post                   Run post-install build steps. Must be explicitly enabled.
                           Official repositories must function without this
                           flag being needed; generally they must provide
                           binaries if there is a native compilation step.
  --pending=token          Include per-addon pending_action in JSON listings for a staged batch.
  --remotes                Automatically adds any specified remotes in the
                           repository to the end of the resolution list.
  --ssl-certs=noverify     Ignores SSL certificate validation. Opens you up to
                           man-in-the-middle attacks.
  --mask                   Excludes the specified addons from the operation
                           you're performing. Can break packages if you exclude
                           dependencies that the addon actually requires to run.
                           Ensure you know what you're doing if you use this.

There exist also other debug commands that are potentially useful, but are
not commonly used publically.

  ppm test <test file>               Runs the specified test suite.
  ppm exec <file|string>             Runs the specified lua file/string with the internal
                                     interpreter.
  ppm download <url> [target]        Downloads the specified URL to stdout,
                                     or to the specified target file.
  ppm hash <file>                    Returns the sha256sum of the file.
  ppm update-checksums <manifest>    Pulls all remote files, computes their
                                     checksums, and updates them in the file.
  ppm extract <file.[tar.gz|zip]>    Extracts the specified archive at
    [target]                         target, or the current working directory.
]]
    )
    if PPM_RUN_FROM_GUI then
      io.stderr:write(colorize("\n\nYou can close this window by pressing Enter.", "cyan"))
      io.stdin:read("*l")
    end
    return 0
  end


  VERBOSE = ARGS["verbose"] or false
  JSON = ARGS["json"] or os.getenv("PPM_JSON")
  QUIET = ARGS["quiet"] or os.getenv("PPM_QUIET")
  EPHEMERAL = ARGS["ephemeral"] or os.getenv("PPM_EPHEMERAL")
  local arg = ARGS["table"] or ARGS["raw"]
  if arg then
    local offset,s,e,i = 1, 1, 0, 1
    local result = {}
    while true do
      if arg:sub(offset, offset) == "{" then
        s,e = arg:find("%b{}", offset)
        if not e then error(string.format("no end to chunk %s", arg:sub(offset))) end
        local amount = arg:sub(offset+1, offset+1) == "{" and 2 or 1
        local chunk = arg:sub(s + amount, e - amount)
        local func, err = load("local addon = ... " .. (amount == 2 and "return" or "") .. " " .. chunk)
        if err then error(string.format("can't parse chunk %s: %s", chunk, err)) end
        result[i] = func
        offset = arg:find(",", e + 1)
        if offset then offset = offset + 1 else offset = #arg end
      else
        s,e = arg:find("%s*,%s*", offset)
        if not e then s,e = #arg+1, #arg end
        if offset >= e then break end
        result[i] = arg:sub(offset, s - 1)
        offset = e + 1
      end
      i = i + 1
    end
    if ARGS["table"] then
      TABLE = result
    else
      RAW = result
    end
  end
  HEADER = ARGS["header"] and { common.split("%s*,%s*", ARGS["header"]) }
  REPOSITORY = ARGS["repository"]
  FORCE = ARGS["force"]
  POST = ARGS["post"]
  CONFIG = ARGS["config"]
  SYMLINK = ARGS["symlink"]
  PROGRESS = ARGS["progress"]
  UPDATE = ARGS["update"]
  REINSTALL = ARGS["reinstall"]
  NO_COLOR = ARGS["no-color"]
  if not NO_NETWORK then NO_NETWORK = ARGS["no-network"] end
  if not NO_GIT then NO_GIT = ARGS["no-git"] end
  DATADIR = common.normalize_path(ARGS["datadir"])
  BINARY = common.normalize_path(ARGS["binary"])
  NO_INSTALL_OPTIONAL = ARGS["no-install-optional"]
  ARCH = ARGS["arch"] or { DEFAULT_ARCH }
  ASSUME_YES = ARGS["assume-yes"] or FORCE
  MOD_VERSION = ARGS["mod-version"] or os.getenv("PPM_MODVERSION")
  assert(not MOD_VERSION or MOD_VERSION == "any" or MOD_VERSION:find("^%d+%.?%d*%.?%d*$"), "--mod-version must be either 'any' or a version number.")
  AUTO_PULL_REMOTES = ARGS["remotes"]
  HOME = (os.getenv("USERPROFILE") or os.getenv("HOME")):gsub(PATHSEP .. "$", "")
  USERDIR = common.normalize_path(ARGS["userdir"]) or os.getenv("PRAGTICAL_USERDIR") or os.getenv("PPM_USERDIR") or ((os.getenv("XDG_CONFIG_HOME") or (HOME .. PATHSEP .. '.config')) .. PATHSEP .. "pragtical")
  CACHEDIR = common.normalize_path(ARGS["cachedir"]) or os.getenv("PPM_CACHE") or ((os.getenv("XDG_CACHE_HOME") or (HOME .. PATHSEP .. ".cache")) .. PATHSEP .. "ppm")
  CONFIGDIR = common.normalize_path(ARGS["configdir"]) or os.getenv("PPM_CONFIG") or ((os.getenv("XDG_CONFIG_HOME") or (HOME .. PATHSEP .. ".config")) .. PATHSEP .. "ppm")
  TMPDIR = common.normalize_path(ARGS["tmpdir"]) or os.getenv("PPM_TMPDIR") or (CACHEDIR .. PATHSEP .. "tmp")
  BOTTLEDIR = common.normalize_path(ARGS["bottledir"]) or os.getenv("PPM_BOTTLEDIR") or ((os.getenv("XDG_STATE_HOME") or (HOME .. PATHSEP .. ".local" .. PATHSEP  .. "state")) .. PATHSEP .. "ppm" .. PATHSEP .. "bottles")
  if ARGS["trace"] then system.trace(true) end


  MASK = {}
  if ARGS["mask"] then
    if type(ARGS["mask"]) ~= "table" then ARGS["mask"] = { ARGS["mask"] } end
    for i,v in ipairs(ARGS["mask"]) do
      MASK[v] = true
    end
  end

  if (not JSON and not QUIET and (TTY or PROGRESS)) or (JSON and PROGRESS) then
    local start_time, last_read
    local function format_bytes(bytes)
      if bytes < 1024 then return string.format("%d B", math.floor(bytes)) end
      if bytes < 1024^2 then return string.format("%.1f KiB", bytes / 1024) end
      if bytes < 1024^3 then return string.format("%.1f MiB", bytes / 1024^2) end
      return string.format("%.2f GiB", bytes / 1024^3)
    end
    if JSON then
      write_progress_bar = function(bytes, total, _, received_objects)
        local progress = { label = progress_bar_label }
        if type(bytes) == "boolean" then
          progress.percent = 1
          last_read = nil
        else
          local now = system.time()
          if last_read and now - last_read < 0.1 then return end
          last_read = now
          progress.detail = format_bytes(bytes)
          if total and total > 0 then
            -- Short fractions remain numbers in core.json; Git totals count objects, not bytes.
            progress.percent = math.min(1, math.floor(1000 * (received_objects or bytes) / total) / 1000)
            if not received_objects then progress.detail = progress.detail .. " / " .. format_bytes(total) end
          end
        end
        io.stdout:write(json.encode({ progress = progress }) .. "\n")
        io.stdout:flush()
      end
    else
      write_progress_bar = function(total_read, total_objects_or_content_length, indexed_objects, received_objects, local_objects, local_deltas, indexed_deltas)
        if type(total_read) == "boolean" then
          if not last_read then io.stdout:write(progress_bar_label) end
          io.stdout:write("\n")
          io.stdout:flush()
          last_read = nil
          return
        end
        if not start_time or not last_read or total_read < last_read then start_time = system.time() end
        local status_line = total_objects_or_content_length and total_objects_or_content_length > 0 and
          string.format("%s [%s/s][%03d%%]: ", format_bytes(total_read), format_bytes(total_read / (system.time() - start_time)), math.floor((received_objects and (received_objects/total_objects_or_content_length) or (total_read/total_objects_or_content_length) or 0)*100)) or
          string.format("%s [%s/s]: ", format_bytes(total_read), format_bytes(total_read / (system.time() - start_time)))
        local terminal_width = system.tcwidth(1)
        if not terminal_width then terminal_width = #status_line + #progress_bar_label end
        local characters_remaining = terminal_width - #status_line
        local message = progress_bar_label:sub(1, characters_remaining)
        io.stdout:write("\r")
        io.stdout:write(status_line .. message)
        io.stdout:flush()
        last_read = total_read
      end
    end
  end



  repositories = {}
  if ARGS[2] == "queue" then
    engage_locks(function() ppm.queue(table.unpack(ARGS, 3)) end, error_handler, lock_warning)
    return
  end
  if ARGS[2] == "stage" and ARGS[4] == "undo" then
    engage_locks(function() ppm.undo_pending(ARGS[3], table.unpack(ARGS, 5)) end, error_handler, lock_warning)
    return
  end
  if ARGS[2] == "purge" then return ppm.purge() end
  local function configure_network()
    if NO_NETWORK then return end
    local ssl_certs = ARGS["ssl-certs"] or os.getenv("PPM_CERTS") or os.getenv("SSL_CERT_DIR") or os.getenv("SSL_CERT_FILE")
    if ssl_certs and ssl_certs ~= "system" and ssl_certs ~= "mozilla" then
      if ssl_certs == "noverify" then
        system.certs("noverify")
      else
        local stat = system.stat(ssl_certs)
        if not stat then error("can't find " .. ssl_certs) end
        system.certs(stat.type, ssl_certs)
      end
    else
      common.mkdirp(CACHEDIR)
      local cert_path = CACHEDIR .. PATHSEP .. "certs.crt"
      -- The Let's Encrypt Root certificate we use to download the
      -- mozilla bundle from curl. Shouldn't happen often, but
      -- unless this certificate is revoked, we should be good until
      -- 2035.
      local lets_encrypt_root_certificate = [[-----BEGIN CERTIFICATE-----
MIIFazCCA1OgAwIBAgIRAIIQz7DSQONZRGPgu2OCiwAwDQYJKoZIhvcNAQELBQAw
TzELMAkGA1UEBhMCVVMxKTAnBgNVBAoTIEludGVybmV0IFNlY3VyaXR5IFJlc2Vh
cmNoIEdyb3VwMRUwEwYDVQQDEwxJU1JHIFJvb3QgWDEwHhcNMTUwNjA0MTEwNDM4
WhcNMzUwNjA0MTEwNDM4WjBPMQswCQYDVQQGEwJVUzEpMCcGA1UEChMgSW50ZXJu
ZXQgU2VjdXJpdHkgUmVzZWFyY2ggR3JvdXAxFTATBgNVBAMTDElTUkcgUm9vdCBY
MTCCAiIwDQYJKoZIhvcNAQEBBQADggIPADCCAgoCggIBAK3oJHP0FDfzm54rVygc
h77ct984kIxuPOZXoHj3dcKi/vVqbvYATyjb3miGbESTtrFj/RQSa78f0uoxmyF+
0TM8ukj13Xnfs7j/EvEhmkvBioZxaUpmZmyPfjxwv60pIgbz5MDmgK7iS4+3mX6U
A5/TR5d8mUgjU+g4rk8Kb4Mu0UlXjIB0ttov0DiNewNwIRt18jA8+o+u3dpjq+sW
T8KOEUt+zwvo/7V3LvSye0rgTBIlDHCNAymg4VMk7BPZ7hm/ELNKjD+Jo2FR3qyH
B5T0Y3HsLuJvW5iB4YlcNHlsdu87kGJ55tukmi8mxdAQ4Q7e2RCOFvu396j3x+UC
B5iPNgiV5+I3lg02dZ77DnKxHZu8A/lJBdiB3QW0KtZB6awBdpUKD9jf1b0SHzUv
KBds0pjBqAlkd25HN7rOrFleaJ1/ctaJxQZBKT5ZPt0m9STJEadao0xAH0ahmbWn
OlFuhjuefXKnEgV4We0+UXgVCwOPjdAvBbI+e0ocS3MFEvzG6uBQE3xDk3SzynTn
jh8BCNAw1FtxNrQHusEwMFxIt4I7mKZ9YIqioymCzLq9gwQbooMDQaHWBfEbwrbw
qHyGO0aoSCqI3Haadr8faqU9GY/rOPNk3sgrDQoo//fb4hVC1CLQJ13hef4Y53CI
rU7m2Ys6xt0nUW7/vGT1M0NPAgMBAAGjQjBAMA4GA1UdDwEB/wQEAwIBBjAPBgNV
HRMBAf8EBTADAQH/MB0GA1UdDgQWBBR5tFnme7bl5AFzgAiIyBpY9umbbjANBgkq
hkiG9w0BAQsFAAOCAgEAVR9YqbyyqFDQDLHYGmkgJykIrGF1XIpu+ILlaS/V9lZL
ubhzEFnTIZd+50xx+7LSYK05qAvqFyFWhfFQDlnrzuBZ6brJFe+GnY+EgPbk6ZGQ
3BebYhtF8GaV0nxvwuo77x/Py9auJ/GpsMiu/X1+mvoiBOv/2X/qkSsisRcOj/KK
NFtY2PwByVS5uCbMiogziUwthDyC3+6WVwW6LLv3xLfHTjuCvjHIInNzktHCgKQ5
ORAzI4JMPJ+GslWYHb4phowim57iaztXOoJwTdwJx4nLCgdNbOhdjsnvzqvHu7Ur
TkXWStAmzOVyyghqpZXjFaH3pO3JLF+l+/+sKAIuvtd7u+Nxe5AW0wdeRlN8NwdC
jNPElpzVmbUq4JUagEiuTDkHzsxHpFKVK7q4+63SM1N95R1NbdWhscdCb+ZAJzVc
oyi3B43njTOQ5yOf+1CceWxG1bQVs5ZufpsMljq4Ui0/1lvh+wjChP4kqKOJ2qxq
4RgqsahDYVvTH9w7jXbyLeiNdd8XM2w9U/t7y0Ff/9yi0GE44Za4rF2LN9d11TPA
mRGunUHBcnWEvgJBQl9nJEiU0Zsnvgc/ubhPgXRR4Xq37Z0j4r7g1SgEEzwxA57d
emyPxgcYxn/eR44/KJ4EBs+lVDR3veyJm+kXQ99b21/+jh5Xos1AnX5iItreGCc=
-----END CERTIFICATE-----]]
      local stat = system.stat(cert_path)
        -- Every 30 days, we should grab a new bundle.
      local cert_contents = stat and stat.modified > (os.time() - 30*86400) and common.read(cert_path) or ""
      if not ssl_certs then
        ssl_certs = cert_contents:find(lets_encrypt_root_certificate, 1, true) and "mozilla" or "system"
      end
      if ssl_certs == "system" then
        local paths = { -- https://serverfault.com/questions/62496/ssl-certificate-location-on-unix-linux#comment1155804_62500
          "/etc/ssl/certs/ca-certificates.crt",                -- Debian/Ubuntu/Gentoo etc.
          "/etc/pki/tls/certs/ca-bundle.crt",                  -- Fedora/RHEL 6
          "/etc/ssl/ca-bundle.pem",                            -- OpenSUSE
          "/etc/pki/tls/cacert.pem",                           -- OpenELEC
          "/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem", -- CentOS/RHEL 7
          "/etc/ssl/cert.pem",                                 -- Alpine Linux (and Mac OSX)
          "/etc/ssl/certs",                                    -- SLES10/SLES11, https://golang.org/issue/12139
          "/system/etc/security/cacerts",                      -- Android
          "/usr/local/share/certs",                            -- FreeBSD
          "/etc/pki/tls/certs",                                -- Fedora/RHEL
          "/etc/openssl/certs",                                -- NetBSD
          "/var/ssl/certs",                                    -- AIX
        }
        if PLATFORM == "windows" then
          system.certs("system", cert_path)
          -- windows is so fucking awful
          -- we check to see if we support the main site that ppm is hoted on, github.com.
          -- if we *cannot* access this site due to ssl error, we switch to mozilla.
          local status, err = pcall(common.get, "https://github.com")
          if not status and err and err:lower():find("verification failed") then
            log.warning("Cannot access github.com with your system certificate bundle (i.e. windows is trash). Defaulting to pulling from https://curl.se/ca/cacert.pem.")
            ssl_certs = "mozilla"
            cert_contents = common.read(cert_path)
          end
          if ARGS["trace"] and VERBOSE then io.stderr:write(cert_contents) end
        else
          local has_certs = false
          for i, path in ipairs(paths) do
            local stat = system.stat(path)
            if stat then
              has_certs = true
              system.certs(stat.type, path)
              break
            end
          end
          if not has_certs then
            log.warning("can't autodetect your system's SSL certificates; please specify specify a certificate bundle or certificate directory with --ssl-certs; defaulting to pulling from https://curl.se/ca/cacert.pem")
            ssl_certs = "mozilla"
          end
        end
      end
      if ssl_certs == "mozilla" then
        if not cert_contents:find(lets_encrypt_root_certificate, 1, true) or #cert_contents < 10000 then
          common.write(cert_path, cert_contents .. lets_encrypt_root_certificate)
          system.certs("file", cert_path)
          common.write(cert_path, lets_encrypt_root_certificate .. "\n" .. common.get("https://curl.se/ca/cacert.pem"))
        end
        system.certs("file", cert_path)
        if ARGS["trace"] and VERBOSE then io.stderr:write(common.read(cert_path)) end
      end
    end
  end

  if ARGS[2] == "apply-pending" or ARGS[2] == "discard-pending" then
    engage_locks(function() ppm.apply_pending(ARGS[3], ARGS[2] == "discard-pending", configure_network) end, error_handler, lock_warning)
    return
  end
  configure_network()

  local ppm_plugins_path = HOME .. PATHSEP .. ".config" .. PATHSEP .. "ppm" .. PATHSEP .. "plugins"
  local ppm_plugins = {}
  if system.stat(ppm_plugins_path) then
    local files = system.ls(ppm_plugins_path)
    ppm_plugins = common.concat(
      common.map(common.grep(files, function(path) return path:find("%.lua$") end), function(path) return ppm_plugins_path .. PATHSEP .. path end),
      common.grep(common.map(common.grep(files, function(path) return not path:find("%.lua$") end), function(path) return ppm_plugins_path .. PATHSEP .. path .. PATHSEP .. "init.lua" end), function(path) return system.stat(path) end)
    )
  end
  local env = setmetatable({}, { __index = _G, __newindex = function(t, k, v) _G[k] = v end })

  for i,v in ipairs(common.concat(ARGS["plugin"] or {}, { common.split(",", os.getenv("PPM_PLUGINS") or "") }, ppm_plugins)) do
    if v ~= "" then
      local contents = v:find("^https?://") and common.get(v) or common.read(v)
      local func, err = load(contents, v, "bt", env)
      if func then
        func()
      else
        log.warning("unable to load ppm plugin " .. v .. ": " .. err)
      end
      if VERBOSE then log.action("Loaded plugin " .. v) end
    end
  end

  for i,v in ipairs(ARGS) do
    if v:find("^%-%-") then
      if #v == 2 then break end
      error("unknown flag " .. v)
    end
  end


  -- Small utility functions that don't play into the larger app; are used for testing
  -- or for handy scripts.
  if ARGS[2] == "test" or ARGS[2] == "exec" then
    local arg = common.slice(ARGS, 4)
    arg[0] = ARGS[1]
    rawset(_G, "arg", arg)
    local chunk, err
    if system.stat(ARGS[3]) then
      chunk, err = load(common.read(ARGS[3]), ARGS[3], "bt", env)
    else
      chunk, err = load(ARGS[3], "", "bt", env)
    end
    if chunk then
      chunk(table.unpack(arg))
    else
      error(err)
    end
    os.exit(0)
  end
  if ARGS[2] == "download" then
    if ARGS[4] then log.progress_action("Downloading " .. ARGS[3]) end
    local file = common.get(ARGS[3], { target = ARGS[4], callback = write_progress_bar });
    if file then print(file) end
    os.exit(0)
  end
  if ARGS[2] == "hash" then
    print(system.hash(ARGS[3], "file"))
    os.exit(0)
  end
  if ARGS[2] == "extract" then
    system.extract(ARGS[3], ARGS[4] or ".")
    os.exit(0)
  end
  if ARGS[2] == "update-checksums" then
    if #ARGS == 2 then error("usage: ppm update-checksums manifest.json") end
    local contents = common.read(ARGS[3])
    local m = json.decode(contents)
    local computed = {}
    local filter
    if #ARGS > 3 then
      filter = {}
      for i, arg in ipairs(ARGS) do
        if i > 3 then filter[arg] = true end
      end
    end
    for _, section in ipairs(common.concat(m.addons or {}, m["pragticals"] or {})) do
      for _, file in ipairs(common.concat({ section }, section.files or {})) do
        if (not filter or (section.id and filter[section.id])) and file.url and file.checksum ~= "SKIP" and type(file.checksum) == "string" then
          log.action("Computing checksum for " .. (section.id or section.version) .. " (" .. file.url .. ")...")
          local checksum = system.hash(common.get(file.url))
          if computed[file.checksum] and computed[file.checksum] ~= checksum then
            error("can't update manifest; existing checksum " .. file.checksum .. " exists in two separate places that now have disparate checksum values")
          end
          computed[file.checksum] = checksum
          contents = contents:gsub(file.checksum, checksum)
        end
      end
    end
    common.write(ARGS[3], contents)
    os.exit(0)
  end
  if ARGS[2] == "manifest" then
    local repo = Repository.url(ARGS[3])
    repo.branch = "master"
    repo:generate_manifest()
    os.exit(0)
  end
  if ARGS[2] == "self-upgrade" then
    ppm.self_upgrade(table.unpack(common.slice(ARGS, 3)))
    os.exit(0)
  end

  if not system.stat(USERDIR) then common.mkdirp(USERDIR) end
  if not system.stat(CACHEDIR) then common.mkdirp(CACHEDIR) end
  if not system.stat(CONFIGDIR) then common.mkdirp(CONFIGDIR) end

  if ARGS[2] == "stage" then
    engage_locks(function()
      assert(not SYMLINK and not POST and not REINSTALL, "unsupported staging option")
      ppm.setup()
      ppm.stage(table.unpack(ARGS, 3))
    end, error_handler, lock_warning)
    return
  end
  if engage_locks(function()
    ppm.setup()
  end, error_handler, lock_warning) then return end

  if ARGS[2] ~= '-' then
    local res
    engage_locks(function()
      res = ppm.run(ARGS)
    end, error_handler, lock_warning)
    if res then
      res()
    end
  else
    while true do
      local line = io.stdin:read("*line")
      if line == "quit" or line == "exit" then return 0 end
      local args = { ARGS[1] }
      local s = 1
      while true do
        local a,e = line:find("%s+", s)
        table.insert(args, line:sub(s, a and (a - 1) or #line))
        if not e then break end
        s = e + 1
      end
      xpcall(function()
        local res
        engage_locks(function()
          res = ppm.run(args)
        end, error_handler, lock_warning)
        if res then
          if type(res) == 'function' then
            res()
          elseif type(res) == 'number' then
            status = res
          end
        end
      end, error_handler)
      actions, warnings = {}, {}
    end
  end
end, error_handler)


return status
