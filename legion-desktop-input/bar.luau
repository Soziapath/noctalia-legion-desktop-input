local core = require("./core.luau")
local panelId = "soziapath/legion-desktop-input:settings"

noctalia.setUpdateInterval(500)

function update()
  local layer = core.state(noctalia.state.get("runtimePath"))
  barWidget.setGlyph("device-gamepad-2")
  barWidget.setText(if layer and layer ~= "" and not barWidget.isVertical() then layer else "")
  barWidget.setTooltip(if layer and layer ~= "" then "Legion Desktop Input · " .. layer else "Legion Desktop Input")
end

function onClick()
  noctalia.togglePanel(panelId)
end
