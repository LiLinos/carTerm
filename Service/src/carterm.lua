-- `require "carterm"` of the scripts (technical-design.md §24.6): the same as the commands of
-- `carterm`, as functions. What takes its time lets the script's other functions run meanwhile.
local host = ...
local tasks = setmetatable({}, { __mode = "k" })
local c, Tab = {}, {}

local function call(what, a)
  local ok, v
  if tasks[coroutine.running()] and coroutine.isyieldable() then
    ok, v = coroutine.yield(what, a or {})
  else
    ok, v = host.does(what, a or {})
  end
  if ok then return v end
  error(v, 3)
end
local function with(a, more)
  local all = {}
  for k, v in pairs(a or {}) do all[k] = v end
  for k, v in pairs(more) do all[k] = v end
  return all
end
local function needs(v, kind, what)
  if type(v) ~= kind then error(what .. ": " .. kind .. " expected, got " .. type(v), 3) end
end

-- A tab: what `carterm tabs --json` says of it, as it was then, and what can be done with it.
Tab.__index = Tab
Tab.__tostring = function(t) return t.name or t.id end
Tab.__eq = function(a, b) return a.id == b.id end
local function tab(t) return t and setmetatable(t, Tab) end

-- Its screen; read(200): so many of the last lines; read{last=true}: what the last command printed.
function Tab:read(o)
  if type(o) == "number" then o = { lines = o } end
  local v = call("look", with(o, { tab = self.id }))
  return v
end
-- Types the text; then keys: "enter", {"esc", "up"}.
function Tab:send(text, keys)
  if type(keys) == "string" then keys = { keys } end
  call("type", { tab = self.id, text = text or "", keys = keys })
end
-- Until the prompt is back; wait("quiet"); wait{text="…", timeout=60}. false: the time was over.
function Tab:wait(o, timeout)
  if type(o) == "number" then o, timeout = nil, o end
  if type(o) == "string" then o = { [o] = true } end
  local v = call("wait", with(o, { tab = self.id, timeout = timeout or (o and o.timeout) }))
  return v
end
-- Another one beside it, on the same machine if none is named.
function Tab:split(o)
  if type(o) == "string" then o = { run = o } end
  o = with(o, { beside = self.id })
  o.split = o.side or o.split or "right"
  o.host = o.host or self.host
  local v = call("open", o)
  return tab(v)
end
function Tab:rename(name) call("rename", { tab = self.id, name = name or "" }) end
function Tab:close(o) call("close", with(o, { tab = self.id })) end
function Tab:select() call("select", { tab = self.id }) end
-- status("building", {progress=40}); status() takes it back.
function Tab:status(text, o) call("status", with(o, { tab = self.id, text = text })) end
-- As it is now; nil: it is gone.
function Tab:info()
  local v = call("tab", { tab = self.id })
  return tab(v)
end

-- What the scripts add.
function c.command(name, f)
  needs(name, "string", "c.command")
  needs(f, "function", "c.command")
  host.command(name, f)
end
function c.on(event, f)
  needs(f, "function", "c.on")
  if not host.on(event, f) then error("no such event: " .. tostring(event), 2) end
end
function c.every(seconds, f)
  needs(seconds, "number", "c.every")
  needs(f, "function", "c.every")
  host.every(seconds, f)
end

-- Tabs.
function c.open(o)
  if type(o) == "string" then o = { host = o } end
  local v = call("open", o)
  return tab(v)
end
function c.tabs()
  local all = call("tabs")
  for _, t in ipairs(all) do tab(t) end
  return all
end
-- By the beginning of its id, its name or a part of that; nil: there is none.
function c.tab(name)
  needs(name, "string", "c.tab")
  local v = call("tab", { tab = name })
  return tab(v)
end

-- Machines. run("pc", "df -h", {cwd=…, timeout=…, job=…}): a table with code, out and err; without
-- a machine, or "", it is this one.
function c.hosts()
  local v = call("hosts")
  return v
end
function c.here()
  local v = call("here")
  return v
end
function c.run(machine, command, o)
  if command == nil then machine, command = "", machine end
  local v = call("run", with(o, { host = machine or "", command = command }))
  return v
end
function c.read(file)
  local v = call("read", { file = file })
  return v
end
function c.write(file, text) call("write", { file = file, text = text }) end
function c.list(folder)
  local v = call("list", { file = folder })
  return v
end
function c.show(file, o) call("show", with(o, { file = file })) end

-- The user.
function c.notify(text, title) call("notify", { text = tostring(text), title = title }) end
-- The answer; nil: none was given.
function c.ask(question, answers)
  local v = call("ask", { title = question, options = answers })
  return v
end

function c.sleep(seconds)
  needs(seconds, "number", "c.sleep")
  call("sleep", { seconds = seconds })
end
function c.log(...)
  local all = table.pack(...)
  for i = 1, all.n do all[i] = tostring(all[i]) end
  host.log(table.concat(all, "\t"))
end
print = c.log
os.exit = function() error("a script of carTerm has no os.exit: return instead", 2) end

package.preload.carterm = function() return c end
-- For whoever starts them: a function as a task, and a tab as the script sees it.
return function(f)
  local t = coroutine.create(f)
  tasks[t] = true
  return t
end, tab
