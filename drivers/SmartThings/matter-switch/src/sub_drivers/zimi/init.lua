-- Copyright © 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

-- Zimi Smarter Switch and Smarter Power Point. On/off, buttons, power and energy use the main driver's handlers; this
-- sub-driver adds one child device per output and per button, writes the device settings (preferences) to Zimi's
-- manufacturer-specific clusters, and sends Identify on momentary push.

local capabilities = require "st.capabilities"
local clusters = require "st.matter.clusters"
local cluster_base = require "st.matter.cluster_base"
local data_types = require "st.matter.data_types"
local device_lib = require "st.device"
local switch_utils = require "switch_utils.utils"
local cfg = require "switch_utils.device_configuration"
local zimi_cfg = require "sub_drivers.zimi.zimi_utils.device_configuration"
local zimi_fields = require "sub_drivers.zimi.zimi_utils.fields"

local device_attr = zimi_fields.device
local switch_attr = zimi_fields.switch


-- [[ PREFERENCES ]] --

local function bool(value) return data_types.validate_or_build_type(value, data_types.Boolean) end
local function uint8(value) return data_types.validate_or_build_type(tonumber(value), data_types.Uint8) end
local function uint32(value) return data_types.validate_or_build_type(tonumber(value), data_types.Uint32) end
local function uint8_or_null(value)
  if tonumber(value) == zimi_fields.PREF_NULL then return data_types.Null(nil) end
  return uint8(value)
end

local function write(device, endpoint_id, cluster_id, attr_id, data)
  device.log.debug(string.format("writing endpoint %d cluster 0x%08X attribute 0x%04X", endpoint_id, cluster_id, attr_id))
  device:send(cluster_base.write(device, endpoint_id, cluster_id, attr_id, nil, data))
end

-- device-wide settings, on the main device only (in profile order, so writes go out in a fixed order)
local DEVICE_PREFERENCES = {
  { "globalOnColor",      device_attr.ON_COLOR,             uint8 },
  { "globalOnSoftTone",   device_attr.ON_SOFT_TONE,         uint8 },
  { "globalOffColor",     device_attr.OFF_COLOR,            uint8 },
  { "globalOffSoftTone",  device_attr.OFF_SOFT_TONE,        uint8 },
  { "ledMode",            device_attr.LED_MODE,             uint8 },
  { "minBrightness",      device_attr.MIN_BRIGHTNESS,       uint8 },
  { "maxBrightness",      device_attr.MAX_BRIGHTNESS,       uint8 },
  { "proxEnable",         device_attr.PROX_ENABLE,          bool },
  { "proxIdleBrightness", device_attr.PROX_IDLE_BRIGHTNESS, uint8 },
}

local function switch_attr_writer(attr_id, build)
  return function(device, ep, value) write(device, ep, zimi_fields.SWITCH_CLUSTER_ID, attr_id, build(value)) end
end

-- settings of one output or button, written on its endpoint (the main device's own endpoint, or a child's),
-- in profile order
local ENDPOINT_PREFERENCES = {
  { "onColor",     switch_attr_writer(switch_attr.ON_COLOR, uint8_or_null) },
  { "onSoftTone",  switch_attr_writer(switch_attr.ON_SOFT_TONE, uint8_or_null) },
  { "offColor",    switch_attr_writer(switch_attr.OFF_COLOR, uint8_or_null) },
  { "offSoftTone", switch_attr_writer(switch_attr.OFF_SOFT_TONE, uint8_or_null) },
  { "autoOffTime", function(device, ep, value)
    local seconds = tonumber(value) or 0
    if seconds > 0 then
      write(device, ep, zimi_fields.SWITCH_CLUSTER_ID, switch_attr.AUTO_OFF_TIME_SECOND, uint32(seconds))
    end
    write(device, ep, zimi_fields.SWITCH_CLUSTER_ID, switch_attr.AUTO_OFF_ENABLE, bool(seconds > 0))
  end },
  { "powerLock", switch_attr_writer(switch_attr.POWER_LOCK_ENABLE, bool) },
  { "startUpOnOff", function(device, ep, value)
    if tonumber(value) == zimi_fields.PREF_NULL then
      -- null means "previous state"; the generated StartUpOnOff:write cannot build a null value
      write(device, ep, clusters.OnOff.ID, clusters.OnOff.attributes.StartUpOnOff.ID, data_types.Null(nil))
    else
      device:send(clusters.OnOff.attributes.StartUpOnOff:write(device, ep, tonumber(value)))
    end
  end },
}

local function changed(device, old_preferences, name)
  -- as in the main driver: a preference that is new to the profile has no old value and is not written
  return device.preferences[name] ~= nil and old_preferences[name] ~= nil and old_preferences[name] ~= device.preferences[name]
end

local function write_changed_preferences(device, old_preferences)
  local main_device, ep
  if device.network_type == device_lib.NETWORK_TYPE_CHILD then
    main_device = device:get_parent_device()
    ep = tonumber(device.parent_assigned_child_key)
  else
    main_device = device
    ep = switch_utils.find_default_endpoint(device)
    for _, spec in ipairs(DEVICE_PREFERENCES) do
      local name, attr_id, build = spec[1], spec[2], spec[3]
      if changed(device, old_preferences, name) then
        write(device, zimi_fields.DEVICE_ENDPOINT, zimi_fields.DEVICE_CLUSTER_ID, attr_id, build(device.preferences[name]))
      end
    end
  end
  if main_device == nil or ep == nil then return end
  for _, spec in ipairs(ENDPOINT_PREFERENCES) do
    local name, write_fn = spec[1], spec[2]
    if changed(device, old_preferences, name) then
      write_fn(main_device, ep, device.preferences[name])
    end
  end
end


-- [[ CAPABILITY HANDLERS ]] --

local function handle_identify(driver, device, cmd)
  local endpoint_id = device:component_to_endpoint(cmd.component)
  device:send(clusters.Identify.server.commands.Identify(device, endpoint_id, zimi_fields.IDENTIFY_TIME_S))
end


-- [[ LIFECYCLE HANDLERS ]] --

local ZimiLifecycleHandlers = {}

function ZimiLifecycleHandlers.do_configure(driver, device)
  if device.network_type == device_lib.NETWORK_TYPE_CHILD then
    -- as in the main driver, a child's first subscribe is done here
    device:subscribe()
    -- a button child created after the main device configured its buttons gets its supported values here
    local main_device = device:get_parent_device()
    local ep = tonumber(device.parent_assigned_child_key)
    if main_device and switch_utils.tbl_contains(zimi_cfg.button_endpoints(main_device), ep) then
      cfg.ButtonCfg.configure_buttons(main_device, { ep })
    end
  else
    -- devices set up here use the Zimi layout (zimi_utils/device_configuration.lua uses_zimi_layout)
    device:set_field(zimi_fields.ZIMI_LAYOUT, true, { persist = true })
    cfg.SwitchCfg.set_device_control_options(device)
    cfg.DeviceCfg.match_profile(driver, device)
  end
end

function ZimiLifecycleHandlers.info_changed(driver, device, event, args)
  local profile_changed = not switch_utils.deep_equals(device.profile, args.old_st_store.profile, { ignore_functions = true })
  if profile_changed then
    if device.network_type == device_lib.NETWORK_TYPE_CHILD then
      device:get_parent_device():subscribe() -- the main device sends the subscription for its children
    else
      device:subscribe()
      cfg.ButtonCfg.configure_buttons(device, zimi_cfg.button_endpoints(device))
    end
  end

  if device.network_type == device_lib.NETWORK_TYPE_MATTER and device.matter_version and args.old_st_store.matter_version
    and device.matter_version.software ~= args.old_st_store.matter_version.software then
    cfg.DeviceCfg.match_profile(driver, device)
  end

  -- A profile change (driver update, re-profiling) can change preference defaults; those are not the user's choice,
  -- so nothing is written to the device then.
  if not profile_changed then
    write_changed_preferences(device, args.old_st_store.preferences or {})
  end
end


-- [[ SUB-DRIVER TEMPLATE ]] --

local zimi_handler = {
  NAME = "Zimi Smarter Handler",
  lifecycle_handlers = {
    doConfigure = ZimiLifecycleHandlers.do_configure,
    infoChanged = ZimiLifecycleHandlers.info_changed,
  },
  capability_handlers = {
    [capabilities.momentary.ID] = {
      [capabilities.momentary.commands.push.NAME] = handle_identify,
    },
  },
  can_handle = require("sub_drivers.zimi.can_handle"),
}

return zimi_handler
