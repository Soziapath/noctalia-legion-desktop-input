local core = require("./core.luau")

local stick = "right"
local component = "x"
local sample = 0.5
local manual = false
local hover = nil

local function slider(minimum, maximum, step, value, onChange)
  return ui.slider({
    min = minimum, max = maximum, step = step, value = value, flexGrow = 1, controlSize = "sm",
    onChange = function(raw)
      local parsed = tonumber(raw)
      if parsed then
        onChange(parsed)
      end
    end,
  })
end

local function sliderRow(name, value, display, minimum, maximum, step, onChange)
  return ui.column({ gap = 2 }, {
    ui.row({ align = "center", justify = "space_between" }, {
      core.text(name, { fontSize = 13 }),
      core.hint(display, { color = "primary" }),
    }),
    slider(minimum, maximum, step, value, onChange),
  })
end

local function rawAxes(view, name)
  if not view.telemetry or not view.telemetry.connected or type(view.telemetry.axes) ~= "table" then
    return 0, 0
  end
  local index = if name == "left" then 1 else 3
  return math.clamp(view.telemetry.axes[index] or 0, -1, 1),
    math.clamp(view.telemetry.axes[index + 1] or 0, -1, 1)
end

local function preview(name, x, y, deadzone)
  local zone = math.max(4, deadzone * 86)
  return ui.column({ align = "center", flexGrow = 1, gap = 3 }, {
    core.text(name, { fontSize = 13, fontWeight = "semibold" }),
    ui.column({
      width = 94, height = 94, align = "center", justify = "center",
      radius = 47, fill = "surface_container", border = "outline_variant",
    }, {
      ui.row({ width = 94, height = 12, align = "center", justify = "center" }, {
        ui.box({ width = zone, height = zone, radius = zone / 2, fill = "outline_variant/0.55", translateY = 6 }),
      }),
      ui.row({ width = 94, height = 12, align = "center", justify = "center" }, {
        ui.box({
          width = 12, height = 12, radius = 6, fill = "primary",
          border = "on_primary", borderWidth = 1,
          translateX = x * 40, translateY = y * 40 - 6,
        }),
      }),
    }),
    core.hint(string.format("X %+.2f     Y %+.2f", x, y), { maxLines = 1 }),
  })
end

local function magnitude(input, deadzone, power)
  return math.max(0, (math.abs(input) - deadzone) / (1 - deadzone)) ^ power
end

local function adapterSettings(view, name)
  local config = view.config
  local override = (config.sticks or {})[name] or {}
  return override, override.deadzone or config.deadzone, override.acceleration or config.acceleration
end

local function render(view)
  local config = view.config
  local override, deadzone, power = adapterSettings(view, stick)
  local leftX, leftY = rawAxes(view, "left")
  local rightX, rightY = rawAxes(view, "right")
  local _, leftDeadzone = adapterSettings(view, "left")
  local _, rightDeadzone = adapterSettings(view, "right")
  local live = view.telemetry and view.telemetry.connected == true
  local testing = manual or not live
  if testing then
    if stick == "left" then
      leftX, leftY = if component == "x" then sample else 0, if component == "y" then sample else 0
    else
      rightX, rightY = if component == "x" then sample else 0, if component == "y" then sample else 0
    end
  end
  local x, y = if stick == "left" then leftX else rightX, if stick == "left" then leftY else rightY
  local input = if component == "x" then x else y
  local axis = string.sub(stick, 1, 1) .. component
  local mapping = core.layerBinding(config, view.layer, "axes", axis)
  local inverted = override["invert_" .. component] == true
  local sensitivity = if mapping then mapping.sensitivity else nil
  local evaluated = hover or math.abs(input)
  local response = magnitude(evaluated, deadzone, power)
  local signedResponse = magnitude(input, deadzone, power) * (if input < 0 then -1 else 1)
  local output = if sensitivity then signedResponse * sensitivity * (if inverted then -1 else 1) else nil
  local heights, diagonal = {}, {}
  for i = 0, 48 do
    local point = i / 48
    table.insert(heights, magnitude(point, deadzone, power))
    table.insert(diagonal, point)
  end

  local previewRows = {
    ui.row({ gap = 12, align = "center", justify = "space_between" }, {
      preview("Left stick", leftX, leftY, leftDeadzone),
      preview("Right stick", rightX, rightY, rightDeadzone),
    }),
    ui.row({ gap = 8, align = "center" }, {
      core.hint(if testing then "Manual preview" else "Live InputPlumber telemetry", { flexGrow = 1 }),
      core.button(if testing then "Use controller" else "Use manual preview", function()
        manual = not testing
        view.render()
      end, { enabled = live == true, variant = "ghost" }),
    }),
  }
  if testing then
    table.insert(previewRows, sliderRow("Test input", sample, string.format("%+.2f", sample), -1, 1, 0.01, function(value)
      sample = value
      view.render()
    end))
  end

  local function tune(key, value)
    view.edit(if view.capabilities.perStick then { "sticks", stick, key } else { key }, value)
  end

  local curveRows = {
    core.tabs({ "left", "right" }, stick, function(value)
      if value then
        stick = value
        hover = nil
        view.render()
      end
    end, { "Left stick", "Right stick" }),
    core.tabs({ "x", "y" }, component, function(value)
      if value then
        component = value
        hover = nil
        view.render()
      end
    end, { "X axis", "Y axis" }),
    ui.graph({
      values = heights, values2 = diagonal, color = "primary", color2 = "outline_variant",
      lineWidth = 2, fillOpacity = 0.15, width = 282, height = 105,
      onPointerMove = "curveHover", onPointerLeave = "curveLeave",
    }),
    core.hint(string.format("Input magnitude %.2f  →  Response %.3f", evaluated, response), { maxLines = 1 }),
    core.hint(if output then string.format("Current output  %+.1f units/sec", output) else "Curve output applies to relative axes."),
    sliderRow("Deadzone", deadzone, string.format("%.3f", deadzone), 0, 0.999, 0.001, function(value)
      tune("deadzone", value)
    end),
    sliderRow("Acceleration", power, string.format("%.2f", power), 0.1, 8, 0.01, function(value)
      tune("acceleration", value)
    end),
  }
  if view.capabilities.perStick then
    table.insert(curveRows, ui.row({ gap = 8, align = "center" }, {
      core.text("Invert " .. string.upper(component), { fontSize = 13 }),
      ui.toggle({
        checked = inverted,
        onChange = function(value)
          view.edit({ "sticks", stick, "invert_" .. component }, value == "true")
        end,
      }),
      core.button("Use global curve", function()
        view.edit({ "sticks", stick }, { invert_x = override.invert_x, invert_y = override.invert_y })
      end, { variant = "ghost", enabled = override.deadzone ~= nil or override.acceleration ~= nil }),
    }))
  else
    table.insert(curveRows, core.hint("This adapter shares the curve between both sticks. Signed sensitivity can invert a relative axis."))
  end

  local axisRows = {
    view.layerPicker(),
    ui.row({ gap = 8, align = "center" }, {
      core.text(core.axisLabels[axis], { flexGrow = 1 }),
      core.button("Edit axis mapping", function()
        view.openAxis(axis)
      end, { variant = "outline" }),
    }),
  }
  if sensitivity then
    table.insert(axisRows, sliderRow("Signed sensitivity", sensitivity, string.format("%+.0f units/sec", sensitivity),
      -10000, 10000, 1, function(value)
        view.edit({ "layers", view.layer, "axes", axis }, { relative = mapping.relative, sensitivity = value })
      end))
  else
    table.insert(axisRows, core.hint("Choose a relative output in Axis mapping to edit its sensitivity."))
  end

  return {
    ui.row({ gap = 10, align = "start" }, {
      ui.column({ flexGrow = 1 }, { core.card("Stick position", previewRows) }),
      ui.column({ flexGrow = 1 }, { core.card("Response curve", curveRows) }),
    }),
    core.card("Axis output", axisRows),
  }
end

return {
  render = render,
  setHover = function(value)
    hover = value and tonumber(value) or nil
  end,
}
