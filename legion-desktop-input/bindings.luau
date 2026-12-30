local core = require("./core.luau")
local json = require("./json.luau")
local category = "Buttons"
local button = "a"
local axis = "rx"
local modifier = "y1"
local comboIndex = 0
local form
local revision = 0

local function bindingType(binding)
  if not json.isObject(binding) then
    return "None"
  elseif binding.key then
    return "Key code"
  elseif binding.action then
    return "Niri action"
  elseif binding.command then
    return "Command"
  end
  return "Disabled"
end

local function describe(binding)
  local kind = bindingType(binding)
  if kind == "Key code" then
    local known = { [1] = "Esc", [28] = "Enter", [272] = "Left click", [273] = "Right click", [274] = "Middle click" }
    return known[binding.key] or "Key " .. binding.key
  elseif kind == "Niri action" then
    return if type(binding.action) == "string" then binding.action else next(binding.action)
  elseif kind == "Command" then
    return binding.command
  end
  return kind
end

local function fields(binding)
  local kind = bindingType(binding)
  local value = ""
  if kind == "Key code" then
    value = tostring(binding.key)
  elseif kind == "Niri action" then
    value = if type(binding.action) == "string" then binding.action else json.encode(binding.action)
  elseif kind == "Command" then
    value = binding.command
  end
  return { kind = kind, value = value }
end

local function decodeBinding(entry)
  if entry.kind == "Disabled" then
    return { disabled = true }
  elseif entry.kind == "None" then
    return json.null
  end
  local value = noctalia.string.trim(entry.value)
  if entry.kind == "Key code" then
    local code = tonumber(value)
    if not code or code % 1 ~= 0 or not ((code >= 1 and code <= 248) or (code >= 272 and code <= 276)) then
      return nil, "Enter a Linux key code from 1–248 or a mouse-button code from 272–276."
    end
    return { key = code }
  elseif entry.kind == "Command" then
    if value == "" then
      return nil, "Choose or enter a command name."
    end
    return { command = value }
  end

  if string.match(value, "^[%a][%w_]*$") then
    return { action = value }
  end
  local action = json.decode(value)
  if not json.isObject(action) then
    return nil, "Enter a Niri action name or a JSON object with one named action."
  end
  local name, args = next(action)
  if not name or not json.isObject(args) or next(action, name) then
    return nil, "The JSON action needs a single name with an arguments object."
  end
  return { action = action }
end

local function bindingFields(view, name, entry, allowNone)
  local kinds = { "Key code", "Niri action", "Command", "Disabled" }
  if allowNone then
    table.insert(kinds, 1, "None")
  end
  local picker = core.field(name, core.select("Binding type", kinds, entry.kind, function(value)
    entry.kind = value
    entry.value = ""
    revision += 1
    view.render()
  end))
  local rows = { picker }
  if entry.kind == "Command" then
    local names = core.keys(view.config.commands)
    table.insert(rows, core.field("Command name", core.select("Choose a command", names, entry.value, function(value)
      entry.value = value
      view.render()
    end)))
  elseif entry.kind == "Key code" or entry.kind == "Niri action" then
    local placeholder = if entry.kind == "Key code" then "28" else '{"CloseWindow":{"id":null}}'
    table.insert(rows, ui.input({
      key = name .. "-" .. revision, value = entry.value, placeholder = placeholder,
      onChange = function(value)
        entry.value = value
      end,
    }))
  end
  return ui.column({ gap = 7 }, rows)
end

local function commitBinding(view, entry, commit)
  local binding, reason = decodeBinding(entry)
  if not binding then
    view.message(reason, true)
    return
  end
  form = nil
  commit(binding)
end

local function buttonEditor(view)
  local labels = {}
  for _, name in ipairs(core.controls) do
    local mapped = core.layerBinding(view.config, view.layer, "buttons", name)
    local label = if view.config.modifiers[name] then "Layer modifier" else describe(mapped)
    table.insert(labels, core.controlLabel(name) .. "  ·  " .. label)
  end
  local mapping = core.layerBinding(view.config, view.layer, "buttons", button)
  local path = { "layers", view.layer, "buttons", button }
  local configured = ((view.config.layers[view.layer] or {}).buttons or {})[button]
  local rows = {
    core.field("Controller button", core.select("Choose a button", core.controls, button, function(value)
      button = value
      form = nil
      view.render()
    end, labels)),
  }
  local heldLayer = view.config.modifiers[button]
  if heldLayer then
    table.insert(rows, core.hint("Hold " .. core.controlLabel(button) .. " to activate the " .. core.labelLayer(heldLayer) .. " layer."))
    return rows
  end
  form = form or fields(mapping)
  if form.kind == "None" then
    form.kind = "Disabled"
  end
  table.insert(rows, bindingFields(view, "Binding type", form, false))
  table.insert(rows, ui.row({ gap = 8, align = "center" }, {
    core.button("Stage button binding", function()
      commitBinding(view, form, function(value) view.edit(path, value) end)
    end, { variant = "primary" }),
    core.button(if configured and view.layer ~= "desktop" and not view.atDefault(path) then "Remove override" else "Restore default", function()
      form = nil
      view.edit(path, nil)
    end, { enabled = view.hasEdit(path), variant = "ghost" }),
  }))
  return rows
end

local function axisMode(mapping)
  if not mapping or mapping.disabled then
    return "Disabled"
  end
  return if mapping.relative ~= nil then "Relative" else "Directional"
end

local function axisEditor(view)
  local labels = {}
  for _, name in ipairs(core.axes) do
    table.insert(labels, core.axisLabels[name] .. "  ·  " .. axisMode(core.layerBinding(view.config, view.layer, "axes", name)))
  end
  local mapping = core.layerBinding(view.config, view.layer, "axes", axis) or {}
  form = form or {
    mode = axisMode(mapping), relative = mapping.relative or 0, speed = tostring(mapping.sensitivity or 1100),
    threshold = tostring(mapping.threshold or 0.65), repeatHz = tostring(mapping.repeat_hz or 0),
    negative = fields(mapping.negative), positive = fields(mapping.positive),
  }
  local path = { "layers", view.layer, "axes", axis }
  local rows = {
    core.field("Stick axis", core.select("Choose an axis", core.axes, axis, function(value)
      axis = value
      form = nil
      revision += 1
      view.render()
    end, labels)),
    core.field("Axis mode", core.select("Axis mode", { "Relative", "Directional", "Disabled" }, form.mode, function(value)
      form.mode = value
      revision += 1
      view.render()
    end)),
  }
  if form.mode == "Relative" then
    table.insert(rows, core.field("Relative output", core.select("Relative output", core.outputCodes, form.relative, function(value)
      form.relative = value
    end, core.outputLabels)))
    table.insert(rows, core.field("Signed sensitivity (−10000 to +10000 units/sec)", ui.input({
      key = "speed-" .. revision, value = form.speed,
      onChange = function(value) form.speed = value end,
    })))
  elseif form.mode == "Directional" then
    table.insert(rows, ui.row({ align = "start", gap = 10 }, {
      ui.column({ flexGrow = 1 }, { bindingFields(view, "Negative direction", form.negative, true) }),
      ui.column({ flexGrow = 1 }, { bindingFields(view, "Positive direction", form.positive, true) }),
    }))
    table.insert(rows, ui.row({ align = "start", gap = 10 }, {
      core.field("Threshold (0.01–1)", ui.input({
        key = "threshold-" .. revision, value = form.threshold, onChange = function(value) form.threshold = value end,
      })),
      core.field("Repeat (0–30 Hz)", ui.input({
        key = "repeat-" .. revision, value = form.repeatHz, onChange = function(value) form.repeatHz = value end,
      })),
    }))
  end
  table.insert(rows, ui.row({ gap = 8, align = "center" }, {
    core.button("Stage axis mapping", function()
      local value
      if form.mode == "Relative" then
        local speed = tonumber(form.speed)
        if not speed or not (speed >= -10000 and speed <= 10000) then
          view.message("Sensitivity must be between −10000 and +10000 units/sec.", true)
          return
        end
        value = { relative = form.relative, sensitivity = speed }
      elseif form.mode == "Directional" then
        local threshold = tonumber(form.threshold)
        local repeatHz = tonumber(form.repeatHz)
        if not threshold or not (threshold >= 0.01 and threshold <= 1)
          or not repeatHz or not (repeatHz >= 0 and repeatHz <= 30)
        then
          view.message("Threshold must be 0.01–1 and repeat must be 0–30 Hz.", true)
          return
        end
        local negative, negativeError = decodeBinding(form.negative)
        local positive, positiveError = decodeBinding(form.positive)
        if not negative or not positive or (negative == json.null and positive == json.null) then
          view.message(negativeError or positiveError or "Set a binding for at least one direction.", true)
          return
        end
        value = { negative = negative, positive = positive, threshold = threshold, repeat_hz = repeatHz }
      else
        value = { disabled = true }
      end
      form = nil
      view.edit(path, value)
    end, { variant = "primary" }),
    core.button("Restore default", function()
      form = nil
      view.edit(path, nil)
    end, { enabled = view.hasEdit(path), variant = "ghost" }),
  }))
  return rows
end

local function comboEditor(view)
  local path = { "layers", view.layer, "combos" }
  local own = (view.config.layers[view.layer] or {}).combos
  local desktop = view.config.layers.desktop.combos
  local combos = if json.isArray(own) then own else if json.isArray(desktop) then desktop else json.array()
  local choices, names = { 0 }, { "New combo" }
  for index, combo in ipairs(combos) do
    table.insert(choices, index)
    local labels = {}
    for _, name in ipairs(combo.buttons) do
      table.insert(labels, core.controlLabel(name))
    end
    table.insert(names, table.concat(labels, " + ") .. "  ·  " .. describe(combo.binding))
  end
  local selected = combos[comboIndex]
  if not form then
    form = { buttons = {}, binding = if selected then fields(selected.binding) else { kind = "Key code", value = "" } }
    for _, name in ipairs(if selected then selected.buttons else {}) do
      form.buttons[name] = true
    end
  end
  local rows = {
    core.hint(if view.layer ~= "desktop" and not json.isArray(own) then "This layer inherits desktop combos." else "Buttons need to be held together to trigger a combo."),
    core.field("Combination", core.select("Choose a combo", choices, comboIndex, function(value)
      comboIndex = value
      form = nil
      view.render()
    end, names)),
    core.hint("Choose at least two buttons."),
  }
  for first = 1, #core.controls, 8 do
    local buttons = {}
    for index = first, math.min(first + 7, #core.controls) do
      local name = core.controls[index]
      table.insert(buttons, core.button(core.controlLabel(name), function()
        form.buttons[name] = not form.buttons[name]
        view.render()
      end, { selected = form.buttons[name] == true, flexGrow = 1, variant = "outline", fontSize = 11 }))
    end
    table.insert(rows, ui.row({ gap = 4, align = "center" }, buttons))
  end
  table.insert(rows, bindingFields(view, "Combo binding", form.binding, false))
  table.insert(rows, ui.row({ gap = 8, align = "center" }, {
    core.button("Stage combo", function()
      local selectedButtons = json.array()
      for _, name in ipairs(core.controls) do
        if form.buttons[name] then
          table.insert(selectedButtons, name)
        end
      end
      if #selectedButtons < 2 then
        view.message("Choose at least two buttons for the combo.", true)
        return
      end
      local wanted = table.clone(selectedButtons)
      table.sort(wanted)
      for index, combo in ipairs(combos) do
        local prior = table.clone(combo.buttons)
        table.sort(prior)
        if index ~= comboIndex and table.concat(wanted, ",") == table.concat(prior, ",") then
          view.message("This button combination already has a binding in the layer.", true)
          return
        end
      end
      commitBinding(view, form.binding, function(value)
        local updated = json.copy(combos)
        if comboIndex == 0 then
          comboIndex = #updated + 1
        end
        updated[comboIndex] = { buttons = selectedButtons, binding = value }
        view.edit(path, updated)
      end)
    end, { variant = "primary" }),
    core.button("Remove combo", function()
      local updated = json.copy(combos)
      table.remove(updated, comboIndex)
      comboIndex = 0
      form = nil
      view.edit(path, updated)
    end, { enabled = selected ~= nil, variant = "ghost" }),
    core.button("Restore default", function()
      comboIndex = 0
      form = nil
      view.edit(path, nil)
    end, { enabled = view.hasEdit(path), variant = "ghost" }),
  }))
  return rows
end

local function modifierEditor(view)
  local layers, names = core.keys(view.config.layers), {}
  for _, name in ipairs(layers) do
    table.insert(names, core.labelLayer(name))
  end
  local path = { "modifiers", modifier }
  if not view.atDefault(path) then
    table.insert(layers, 1, "")
    table.insert(names, 1, "No layer")
  end
  local labels = {}
  for _, name in ipairs(core.controls) do
    table.insert(labels, core.controlLabel(name))
  end
  return {
    core.hint("Hold a modifier to switch layers while the button is pressed."),
    core.field("Modifier button", core.select("Choose a button", core.controls, modifier, function(value)
      modifier = value
      view.render()
    end, labels)),
    core.field("Held layer", core.select("Choose a layer", layers, view.config.modifiers[modifier] or "", function(value)
      view.edit(path, if value == "" then nil else value)
    end, names)),
    core.button("Restore default", function()
      view.edit(path, nil)
    end, { enabled = view.hasEdit(path), variant = "ghost" }),
  }
end

return {
  openAxis = function(value)
    category = "Axes"
    axis = value
    form = nil
    revision += 1
  end,
  reset = function()
    comboIndex = 0
    form = nil
    revision += 1
  end,
  render = function(view)
    local editors = { Buttons = buttonEditor, Axes = axisEditor, Combos = comboEditor, Modifiers = modifierEditor }
    local rows = {
      core.tabs({ "Buttons", "Axes", "Combos", "Modifiers" }, category, function(value)
        if value and value ~= category then
          category = value
          comboIndex = 0
          form = nil
          revision += 1
          view.render()
        end
      end),
    }
    if category ~= "Modifiers" then
      table.insert(rows, view.layerPicker())
    end
    table.insert(rows, core.card(category, editors[category](view)))
    return rows
  end,
}
