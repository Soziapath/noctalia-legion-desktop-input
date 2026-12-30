local core = require("./core.luau")
local json = require("./json.luau")
local sticks = require("./sticks.luau")
local bindings = require("./bindings.luau")

local tabs = { "Sticks", "Bindings", "Commands", "Profiles" }
local page = "Sticks"
local editingLayer = "desktop"
local activeLayer, telemetry
local open = false
local busy = false
local setting
local defaults = {}
local draft = {}
local savedDraft = {}
local effective
local activeProfile, selectedProfile
local status, statusError
local confirmation
local newName, transferPath = "", ""
local commandName, commandArguments, commandDraftName = nil, "", ""
local commandRevision = 0

local render

local function message(text, isError)
  status, statusError = text, isError == true
  render()
end

local function get(value, path)
  for _, key in ipairs(path) do
    if not json.isObject(value) then
      return nil
    end
    value = value[key]
  end
  return value
end

local function dirty()
  return json.encode(draft) ~= json.encode(savedDraft)
end

local function changeDraft(newDraft, savePoint)
  draft = newDraft
  effective = core.merge(defaults, draft)
  if savePoint then
    savedDraft = json.copy(draft)
  end
  if not effective.layers[editingLayer] then
    editingLayer = "desktop"
  end
end

local function edit(path, value)
  if busy then
    return
  end
  local node = draft
  local ancestors = {}
  for index = 1, #path - 1 do
    local key = path[index]
    table.insert(ancestors, { node, key })
    if not json.isObject(node[key]) then
      node[key] = {}
    end
    node = node[key]
  end
  node[path[#path]] = value
  for index = #ancestors, 1, -1 do
    local parent, key = table.unpack(ancestors[index])
    if next(parent[key]) == nil then
      parent[key] = nil
    end
  end
  changeDraft(draft, false)
  status, statusError = nil, false
  render()
end

local function resetForms()
  bindings.reset()
  commandName, commandArguments, commandDraftName = nil, "", ""
  commandRevision += 1
end

local function install(response)
  setting = response
  noctalia.state.set("runtimePath", response.runtimePath)
  defaults = assert(json.decode(response.defaultsText))
  activeProfile = response.activeProfile
  selectedProfile = activeProfile
  changeDraft(assert(json.decode(response.configText)), true)
  resetForms()
end

local function execute(verb, data, onSuccess)
  if busy then
    return
  end
  busy = true
  status, statusError = nil, false
  render()
  core.command(verb, data, function(response, problem)
    busy = false
    if not response then
      message(problem, true)
      return
    end
    onSuccess(response)
    render()
  end)
end

local function refresh()
  execute("load", nil, function(response)
    install(response)
  end)
end

local function confirm(text, callback)
  confirmation = { text = text, action = callback }
  render()
end

local function whenDraftCanChange(callback)
  if dirty() then
    confirm("Discard the staged changes and continue?", callback)
  else
    callback()
  end
end

local function apply()
  if not setting or setting.configWritable ~= true or busy then
    return
  end
  execute("apply", {
    configText = json.encode(draft), expectedConfigText = setting.configText, profile = selectedProfile,
  }, function(response)
    install(response)
    status = if response.capabilities.liveReload then "Applied to the running adapter." else "Applied and restarted the adapter."
  end)
end

local function layerPicker()
  local choices, labels = core.keys(effective.layers), {}
  for _, layer in ipairs(choices) do
    table.insert(labels, core.labelLayer(layer))
  end
  return core.field("Editing layer", core.select("Choose a layer", choices, editingLayer, function(layer)
    editingLayer = layer
    bindings.reset()
    render()
  end, labels))
end

local function chooseProfile(name)
  whenDraftCanChange(function()
    if name == "" then
      selectedProfile = nil
      changeDraft(assert(json.decode(setting.configText)), true)
      resetForms()
      status = nil
      render()
    else
      execute("profile-load", { name = name }, function(response)
        selectedProfile = name
        setting.profiles = response.profiles
        changeDraft(assert(json.decode(response.configText)), true)
        resetForms()
        status = "Loaded " .. name .. " for editing."
      end)
    end
  end)
end

local function profileResponse(name, explanation)
  return function(response)
    selectedProfile = name
    setting.profiles = response.profiles
    if name == activeProfile and response.configText ~= setting.configText then
      activeProfile = nil
    end
    changeDraft(assert(json.decode(response.configText)), true)
    resetForms()
    status = explanation
  end
end

local function profilesPage()
  local available, labels = { "" }, { "Running configuration" }
  for _, name in ipairs(setting.profiles or {}) do
    table.insert(available, name)
    table.insert(labels, if name == activeProfile then name .. "  ·  active" else name)
  end
  local selected = selectedProfile ~= nil
  local name = selectedProfile
  local rows = {
    core.card("Named profiles", {
      core.field("Edit profile", core.select("Choose a profile", available, name or "", chooseProfile, labels, not busy)),
      ui.row({ gap = 7, align = "center" }, {
        core.button("Save changes", function()
          execute("profile-save", { name = name, configText = json.encode(draft) }, profileResponse(name, "Saved " .. name .. "."))
        end, { enabled = selected and dirty() and not busy, variant = "primary" }),
        core.button("Reset profile", function()
          confirm("Reset " .. name .. " to the adapter defaults?", function()
            execute("profile-reset", { name = name }, profileResponse(name, "Reset " .. name .. " to the defaults."))
          end)
        end, { enabled = selected and not busy, variant = "outline" }),
        core.button("Delete profile", function()
          confirm("Delete " .. name .. " from saved profiles?", function()
            execute("profile-delete", { name = name }, function(response)
              setting.profiles = response.profiles
              if activeProfile == name then
                activeProfile = nil
              end
              selectedProfile = nil
              changeDraft(assert(json.decode(setting.configText)), true)
              resetForms()
              status = "Deleted " .. name .. "."
            end)
          end)
        end, { enabled = selected and not busy, variant = "ghost" }),
      }),
    }),
    core.card("Add a profile", {
      core.field("New profile name", ui.input({
        key = "profile-name", value = newName, placeholder = "e.g. Precision pointer", enabled = not busy,
        onChange = function(value) newName = value end,
      })),
      ui.row({ gap = 7, align = "center" }, {
        core.button("Create from defaults", function()
          local target = noctalia.string.trim(newName)
          whenDraftCanChange(function()
            execute("profile-create", { name = target }, profileResponse(target, "Created " .. target .. "."))
          end)
        end, { enabled = not busy }),
        core.button("Save draft as new", function()
          local target = noctalia.string.trim(newName)
          execute("profile-create", { name = target, configText = json.encode(draft) }, profileResponse(target, "Created " .. target .. "."))
        end, { enabled = not busy }),
        core.button("Duplicate saved", function()
          local target = noctalia.string.trim(newName)
          whenDraftCanChange(function()
            execute("profile-duplicate", { name = name, newName = target }, profileResponse(target, "Duplicated " .. name .. "."))
          end)
        end, { enabled = selected and not busy }),
      }),
    }),
    core.card("Transfer JSON", {
      core.field("Profile file path", ui.input({
        key = "transfer-path", value = transferPath, placeholder = "~/Documents/legion-input.json", enabled = not busy,
        onChange = function(value) transferPath = value end,
      })),
      ui.row({ gap = 7, align = "center" }, {
        core.button("Import as new profile", function()
          local target = noctalia.string.trim(newName)
          local path = noctalia.string.trim(transferPath)
          whenDraftCanChange(function()
            execute("profile-import", { name = target, path = path }, profileResponse(target, "Imported " .. target .. "."))
          end)
        end, { enabled = not busy }),
        core.button("Export saved profile", function()
          local path = noctalia.string.trim(transferPath)
          execute("profile-export", { name = name, path = path }, function(response)
            status = "Exported to " .. response.path
          end)
        end, { enabled = selected and not busy }),
      }),
    }),
    core.card("Running configuration", {
      core.hint(setting.configPath, { maxLines = 2 }),
      core.hint(if setting.capabilities.liveReload then "Apply uses the daemon’s live reload." else "Apply restarts the user service."),
      ui.row({ gap = 7, align = "center" }, {
        core.button("Reload from disk", function()
          whenDraftCanChange(refresh)
        end, { enabled = not busy, variant = "outline" }),
        core.button("Stage adapter defaults", function()
          confirm("Replace the draft with the adapter defaults?", function()
            changeDraft({}, false)
            resetForms()
            status = "Adapter defaults staged."
          end)
        end, { enabled = not busy, variant = "ghost" }),
      }),
    }),
  }
  return rows
end

local function commandsPage()
  local commands = effective.commands or {}
  local choices, labels = { "" }, { "New command" }
  for _, name in ipairs(core.keys(commands)) do
    table.insert(choices, name)
    table.insert(labels, name)
  end
  return {
    core.card("Command definitions", {
      core.hint("Bindings refer to a command name. Enter arguments as a JSON array, starting with the executable."),
      core.field("Command", core.select("Choose a command", choices, commandName or "", function(value)
        commandName = if value == "" then nil else value
        commandDraftName = value
        commandArguments = if commandName then json.encode(commands[commandName]) else ""
        commandRevision += 1
        render()
      end, labels)),
      core.field("Name", ui.input({
        key = "command-name-" .. commandRevision, value = commandDraftName, placeholder = "e.g. terminal",
        enabled = commandName == nil, onChange = function(value) commandDraftName = value end,
      })),
      core.field("Executable and arguments", ui.input({
        key = "command-argv-" .. commandRevision, value = commandArguments, placeholder = '["foot","--app-id","controller-terminal"]',
        multiline = true, height = 68, onChange = function(value) commandArguments = value end,
      })),
      ui.row({ gap = 7, align = "center" }, {
        core.button("Stage command", function()
          local name = noctalia.string.trim(commandDraftName)
          local argv = json.decode(commandArguments)
          if name == "" or not json.isArray(argv) or #argv == 0 then
            message("Enter a command name and a nonempty JSON array.", true)
            return
          end
          if commands[name] and commandName ~= name then
            message("Choose the existing command to edit it.", true)
            return
          end
          for index, value in ipairs(argv) do
            if type(value) ~= "string" or (index == 1 and value == "") then
              message("The executable and each argument must be a string.", true)
              return
            end
          end
          commandName = name
          edit({ "commands", name }, argv)
        end, { variant = "primary", enabled = not busy }),
        core.button("Restore default", function()
          local name = commandName
          commandArguments = if defaults.commands[name] then json.encode(defaults.commands[name]) else ""
          if not defaults.commands[name] then
            commandName, commandDraftName = nil, ""
          end
          commandRevision += 1
          edit({ "commands", name }, nil)
        end, { variant = "ghost", enabled = commandName ~= nil and get(draft, { "commands", commandName }) ~= nil and not busy }),
      }),
    }),
  }
end

render = function()
  if not open then
    return
  end
  local adapter = if not activeLayer or activeLayer == "" then "Layer unavailable" else core.labelLayer(activeLayer) .. " layer"
  local rows = {
    ui.row({ gap = 9, align = "center" }, {
      ui.glyph({ name = "device-gamepad-2", size = 25, color = "primary" }),
      ui.column({ gap = 2, flexGrow = 1 }, {
        core.text("Legion Desktop Input", { fontSize = 21, fontWeight = "bold", maxLines = 1 }),
        core.hint("InputPlumber  ·  " .. adapter, { maxLines = 1 }),
      }),
      core.button("Close", function() panel.close() end, { variant = "ghost" }),
    }),
  }
  if not setting then
    table.insert(rows, core.hint(status or "Loading adapter configuration…", {
      color = if statusError then "error" else nil,
    }))
    if not busy then
      table.insert(rows, core.button("Retry", refresh, { variant = "primary" }))
    end
    panel.render(ui.column({ gap = 10 }, rows))
    return
  end
  table.insert(rows, core.tabs(tabs, page, function(value)
    if value and value ~= page and not busy then
      page = value
      confirmation = nil
      render()
    end
  end))
  local content
  if page == "Profiles" then
    content = profilesPage()
  elseif page == "Commands" then
    content = commandsPage()
  else
    local view = {
      config = effective, capabilities = setting.capabilities, layer = editingLayer,
      telemetry = telemetry, edit = edit, render = render, message = message,
      layerPicker = layerPicker,
      hasEdit = function(path) return get(draft, path) ~= nil end,
      atDefault = function(path) return get(defaults, path) ~= nil end,
      openAxis = function(axis)
        bindings.openAxis(axis)
        page = "Bindings"
        render()
      end,
    }
    content = if page == "Sticks" then sticks.render(view) else bindings.render(view)
  end
  table.insert(rows, ui.scroll({ key = "page-" .. page, flexGrow = 1, gap = 10, paddingH = 1 }, content))
  if confirmation then
    table.insert(rows, ui.row({ gap = 8, align = "center" }, {
      core.hint(confirmation.text, { flexGrow = 1 }),
      core.button("Cancel", function()
        confirmation = nil
        render()
      end, { variant = "ghost" }),
      core.button("Continue", function()
        local action = confirmation.action
        confirmation = nil
        action()
        render()
      end, { variant = "primary" }),
    }))
  end
  if status or setting.applyProblem or busy then
    table.insert(rows, core.hint(status or setting.applyProblem or "Working…", {
      color = if statusError or (not status and setting.applyProblem) then "error" else nil,
    }))
  end
  table.insert(rows, ui.separator({ color = "outline_variant" }))
  table.insert(rows, ui.row({ gap = 7, align = "center" }, {
    core.hint((selectedProfile or "Running configuration") .. (if dirty() then "  ·  Staged changes" else ""), {
      flexGrow = 1, maxLines = 1,
    }),
    core.button("Discard draft", function()
      changeDraft(json.copy(savedDraft), false)
      resetForms()
      message("Staged changes discarded.", false)
    end, { variant = "ghost", enabled = dirty() and not busy }),
    core.button("Apply", apply, { variant = "primary", enabled = setting.configWritable == true and not busy }),
  }))
  panel.render(ui.column({ gap = 10, flexGrow = 1, align = "stretch" }, rows))
end

function curveHover(value)
  sticks.setHover(value)
  render()
end

function curveLeave()
  sticks.setHover(nil)
  if page == "Sticks" then
    render()
  end
end

function onOpen()
  open = true
  activeLayer, telemetry = core.state(setting and setting.runtimePath)
  noctalia.setUpdateInterval(100)
  if not setting or (not dirty() and not selectedProfile and not busy) then
    refresh()
  end
  render()
end

function onClose()
  open = false
  confirmation = nil
  sticks.setHover(nil)
  noctalia.setUpdateInterval(1000)
end

function update()
  if not open then
    return
  end
  local layer, sample = core.state(setting and setting.runtimePath)
  local layerChanged = activeLayer ~= layer
  local sampleChanged = if sample and telemetry then
    sample.connected ~= telemetry.connected
      or table.concat(sample.axes or {}, ",") ~= table.concat(telemetry.axes or {}, ",")
    else sample ~= telemetry
  activeLayer, telemetry = layer, sample
  if layerChanged or (sampleChanged and page == "Sticks") then
    render()
  end
end
