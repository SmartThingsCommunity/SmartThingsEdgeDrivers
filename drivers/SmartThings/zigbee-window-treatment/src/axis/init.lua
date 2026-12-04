-- Copyright 2022 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0



local capabilities = require "st.capabilities"
local device_management = require "st.zigbee.device_management"
local window_shade_utils = require "window_shade_utils"
local axis_utils = require "axis.axis_utils"
local zcl_clusters = require "st.zigbee.zcl.clusters"
local utils = require "st.utils"

local Basic = zcl_clusters.Basic
local Level = zcl_clusters.Level
local PowerConfiguration = zcl_clusters.PowerConfiguration
local WindowCovering = zcl_clusters.WindowCovering

local SOFTWARE_VERSION = "software_version"


-- Commands
local function send_level(device, command, level)
  device:send_to_component(command.component, Level.server.commands.MoveToLevelWithOnOff(device, utils.round(level/100.0 * 254)))
end

local window_shade_level_cmd_handler = axis_utils.build_set_level_handler(send_level)

local function window_shade_preset_cmd(driver, device, command)
  local level = window_shade_utils.get_preset_level(device, command.component)
  axis_utils.set_level(device, command, level, send_level)
end

local function window_shade_pause_cmd(driver, device, command)
  device.thread:call_with_delay(5, function(d)
    device:send(Level.attributes.CurrentLevel:read(device))
    end
  )
end

local function window_shade_open_cmd(driver, device, command)
  axis_utils.set_level(device, command, 100, send_level)
end

local function window_shade_close_cmd(driver, device, command)
  axis_utils.set_level(device, command, 0, send_level)
end

-- Common
local function level_attr_handler(driver, device, value, zb_rx)
  local level = utils.round((value.value/254.0) * 100)
  device:emit_event(capabilities.windowShadeLevel.shadeLevel(level))
  axis_utils.handle_window_shade(device, level)
end

local do_refresh = function(self, device)
  device:send(Level.attributes.CurrentLevel:read(device))
  device:send(PowerConfiguration.attributes.BatteryPercentageRemaining:read(device))
  device:send(Basic.attributes.SWBuildID:read(device))
end

-- Attr Handlers
local function basic_software_version_attr_handler(driver, device, value, zb_rx)
  -- The version string is usually in the format of A.B.C.DDDD
  -- Such as: 102-5.3.5.1125
  -- We want the last 4
  local version = tonumber(string.sub(value.value, -4))

  device:set_field(SOFTWARE_VERSION, version, {persist = true})
end

local do_configure = function(self, device)
  device:send(device_management.build_bind_request(device, Level.ID, self.environment_info.hub_zigbee_eui))
  device:send(Level.attributes.CurrentLevel:configure_reporting(device, 1, 3600, 1))
  device:send(device_management.build_bind_request(device, WindowCovering.ID, self.environment_info.hub_zigbee_eui))
  device:send(WindowCovering.attributes.CurrentPositionLiftPercentage:configure_reporting(device, 1, 3600, 1))
  device:send(device_management.build_bind_request(device, PowerConfiguration.ID, self.environment_info.hub_zigbee_eui))
  device:send(PowerConfiguration.attributes.BatteryPercentageRemaining:configure_reporting(device, 1, 3600, 1))
  device:refresh()
end

local device_added = function(self, device)
  device:emit_event(capabilities.windowShade.supportedWindowShadeCommands({"open", "close", "pause"}, { visibility = { displayed = false } }))
  device:set_field(SOFTWARE_VERSION, 0)
  device:send(Basic.attributes.SWBuildID:read(device))
end

local axis_handler = {
  NAME = "AXIS Gear Handler",
  capability_handlers = {
    [capabilities.windowShadeLevel.ID] = {
      [capabilities.windowShadeLevel.commands.setShadeLevel.NAME] = window_shade_level_cmd_handler
    },
    [capabilities.windowShadePreset.ID] = {
      [capabilities.windowShadePreset.commands.presetPosition.NAME] = window_shade_preset_cmd
    },
    [capabilities.windowShade.ID] = {
      [capabilities.windowShade.commands.open.NAME] = window_shade_open_cmd,
      [capabilities.windowShade.commands.close.NAME] = window_shade_close_cmd,
      [capabilities.windowShade.commands.pause.NAME] = window_shade_pause_cmd
    },
    [capabilities.refresh.ID] = {
      [capabilities.refresh.commands.refresh.NAME] = do_refresh,
    }
  },
  zigbee_handlers = {
    attr = {
      [Basic.ID] = {
        [Basic.attributes.SWBuildID.ID] = basic_software_version_attr_handler
      },
      [Level.ID] = {
        [Level.attributes.CurrentLevel.ID] = level_attr_handler
      }
    }
  },
  lifecycle_handlers = {
    added = device_added,
    doConfigure = do_configure,
  },
  sub_drivers = require("axis.sub_drivers"),
  can_handle = require("axis.can_handle"),
}

return axis_handler
