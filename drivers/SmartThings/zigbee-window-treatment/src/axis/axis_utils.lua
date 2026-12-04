-- Copyright 2025 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

local capabilities = require "st.capabilities"

local axis_utils = {}

axis_utils.DEFAULT_LEVEL = 0

-- Optimistically emits the target level and the direction of travel, then sends the level to the device.
-- `send_level(device, command, level)` is the only part that differs between the AXIS Gear variants.
axis_utils.set_level = function(device, command, level, send_level)
  local current_level = device:get_latest_state("main", capabilities.windowShadeLevel.ID,
    capabilities.windowShadeLevel.shadeLevel.NAME) or axis_utils.DEFAULT_LEVEL
  device:emit_event(capabilities.windowShadeLevel.shadeLevel(level))
  -- Opening or Closing
  local windowShade = capabilities.windowShade.windowShade
  device:emit_event(level > current_level and windowShade.opening() or windowShade.closing())
  -- Send Zigbee command
  send_level(device, command, level)
end

axis_utils.build_set_level_handler = function(send_level)
  return function(driver, device, command)
    axis_utils.set_level(device, command, command.args.shadeLevel, send_level)
  end
end

-- Resting state for a reported level
axis_utils.handle_window_shade = function(device, current_level)
  local windowShade = capabilities.windowShade.windowShade
  if current_level > 0 and current_level < 99 then
    device:emit_event(windowShade.partially_open())
  elseif current_level >= 99 then
    device:emit_event(windowShade.open())
  else
    device:emit_event(windowShade.closed())
  end
end

return axis_utils
