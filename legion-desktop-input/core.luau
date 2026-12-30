local json = require("./json.luau")
local M = {}
local runtime = noctalia.getenv("XDG_RUNTIME_DIR")

M.axes = { "lx", "ly", "rx", "ry" }
M.controls = { "a", "b", "x", "y", "lb", "rb", "lt", "rt", "r3", "left", "right", "up", "down", "start", "y1", "y2" }
M.buttonLabels = { left = "D-pad left", right = "D-pad right", up = "D-pad up", down = "D-pad down" }
M.axisLabels = { lx = "Left X", ly = "Left Y", rx = "Right X", ry = "Right Y" }
M.outputCodes = { 0, 1, 6, 8 }
M.outputLabels = { "Pointer X", "Pointer Y", "Horizontal scroll", "Vertical scroll" }

function M.controlLabel(name)
  return M.buttonLabels[name] or string.upper(name)
end

function M.keys(values)
  local keys = {}
  for key in pairs(values or {}) do
    table.insert(keys, key)
  end
  table.sort(keys)
  return keys
end

-- Keep this precedence aligned with the adapter's JSON override merge.
function M.merge(base, override)
  if not json.isObject(base) or not json.isObject(override)
    or override.key ~= nil or override.action ~= nil or override.command ~= nil or override.disabled ~= nil
    or (override.relative ~= nil and (base.negative ~= nil or base.positive ~= nil))
    or ((override.negative ~= nil or override.positive ~= nil) and base.relative ~= nil)
    or base.disabled ~= nil
  then
    return json.copy(override)
  end
  local merged = json.copy(base)
  for key, value in pairs(override) do
    merged[key] = M.merge(merged[key], value)
  end
  return merged
end

function M.layerBinding(config, layer, group, key)
  local current = config.layers[layer] or {}
  local desktop = config.layers.desktop or {}
  return (current[group] or {})[key] or (desktop[group] or {})[key]
end

function M.labelLayer(name)
  return string.upper(string.sub(name, 1, 1)) .. string.sub(name, 2)
end

function M.command(verb, data, callback)
  local directory = noctalia.pluginDir()
  local launcher = directory and directory .. "/legion-input-widget"
  local args
  if launcher and noctalia.fileExists(launcher) then
    args = { launcher, verb }
  elseif noctalia.commandExists("legion-input-widget") then
    args = { "legion-input-widget", verb }
  elseif directory and noctalia.commandExists("python3") then
    args = { "python3", directory .. "/legion_input_widget.py", verb }
  else
    callback(nil, "Install the plugin package or add Python 3 to Noctalia’s PATH.")
    return
  end
  if data then
    local encoded, why = noctalia.json.encode(data)
    if not encoded then
      callback(nil, why or "Could not encode the request.")
      return
    end
    table.insert(args, encoded)
  end
  local accepted = noctalia.runAsync(args, function(result)
    if result.timedOut or result.stdoutTruncated then
      callback(nil, if result.timedOut then "The configuration helper timed out." else "The configuration exceeds Noctalia’s output limit.")
      return
    end
    local response = noctalia.json.decode(result.stdout)
    if type(response) ~= "table" or response.ok ~= true then
      local message = if type(response) == "table" then response.error else noctalia.string.trim(result.stderr)
      callback(nil, if message and message ~= "" then message else "No response from the configuration helper.")
      return
    end
    callback(response)
  end, 45000)
  if not accepted then
    callback(nil, "Noctalia could not start the configuration helper.")
  end
end

function M.state(runtimePath)
  local directory = runtimePath or (runtime and runtime .. "/legion-desktop-input")
  if not directory then
    return nil, nil
  end
  local path = directory .. "/telemetry.json"
  local text = noctalia.readFile(path)
  local telemetry = text and noctalia.json.decode(text)
  if type(telemetry) == "table" and telemetry.version == 1 and telemetry.backend == "inputplumber" then
    local info = noctalia.fileInfo(path)
    if not info or noctalia.nowMs() - info.mtime * 1000 > 4000 then
      return nil, nil
    end
    return telemetry.layer, telemetry
  end
  local layer = noctalia.readFile(directory .. "/layer")
  return layer and noctalia.string.trim(layer), nil
end

function M.text(text, props)
  local properties = table.clone(props or {})
  properties.text = text
  return ui.label(properties)
end

function M.hint(text, props)
  local properties = table.clone(props or {})
  properties.color = properties.color or "on_surface_variant"
  properties.fontSize = properties.fontSize or 12
  properties.maxLines = properties.maxLines or 4
  return M.text(text, properties)
end

function M.card(title, children)
  local rows = { M.text(title, { fontSize = 15, fontWeight = "semibold" }) }
  for _, child in ipairs(children) do
    table.insert(rows, child)
  end
  return ui.column({
    gap = 9, padding = 12, radius = 12, fill = "surface_container_high", border = "outline_variant",
  }, rows)
end

function M.button(text, callback, props)
  local properties = table.clone(props or {})
  properties.text = text
  properties.onClick = callback
  properties.controlSize = properties.controlSize or "sm"
  return ui.button(properties)
end

function M.select(label, values, current, onChange, labels, enabled)
  local selectedIndex = -1
  for i, value in ipairs(values) do
    if value == current then
      selectedIndex = i - 1
    end
  end
  return ui.select({
    options = labels or values, placeholder = label, selectedIndex = selectedIndex, enabled = enabled ~= false,
    onChange = function(index)
      local value = values[(tonumber(index) or -1) + 1]
      if value ~= nil then
        onChange(value)
      end
    end,
  })
end

function M.tabs(values, selected, onChange, labels)
  local selectedIndex = 0
  local options = {}
  for i, value in ipairs(values) do
    options[i] = { label = if labels then labels[i] else value, value = value }
    if value == selected then
      selectedIndex = i - 1
    end
  end
  return ui.segmented({ options = options, selectedIndex = selectedIndex, onChange = function(_, value)
    onChange(value)
  end })
end

function M.field(label, control)
  return ui.column({ gap = 4, flexGrow = 1 }, { M.hint(label), control })
end

return M
