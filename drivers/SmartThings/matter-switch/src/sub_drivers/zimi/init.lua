-- Copyright © 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

-- Zimi Smarter Switch and Smarter Power Point: writes the device settings (preferences) to Zimi's manufacturer-specific
-- clusters and sends Identify on momentary push. Everything else is handled by the main driver.

local capabilities = require "st.capabilities"
local clusters = require "st.matter.clusters"
local cluster_base = require "st.matter.cluster_base"
local data_types = require "st.matter.data_types"
local device_lib = require "st.device"
local button_cfg = require "switch_utils.device_configuration".ButtonCfg
local device_cfg = require "switch_utils.device_configuration".DeviceCfg
local switch_utils = require "switch_utils.utils"
local zimi_fields = require "sub_drivers.zimi.zimi_utils.fields"


-- [[ PREFERENCES ]] --

local function write_attribute(device, endpoint_id, cluster_id, attr_id, data_type, value)
  if type(value) == "string" then -- enumeration preferences are strings
    value = tonumber(value)
  end
  local data = data_types.validate_or_build_type(value, data_type)
  device:send(cluster_base.write(device, endpoint_id, cluster_id, attr_id, nil, data))
end

local function write_auto_off_time(device, endpoint_id, value)
  local seconds = tonumber(value) or 0
  if seconds > 0 then
    write_attribute(device, endpoint_id, zimi_fields.SWITCH_CLUSTER_ID,
      zimi_fields.switch.AUTO_OFF_TIME_SECOND, data_types.Uint32, seconds)
  end
  write_attribute(device, endpoint_id, zimi_fields.SWITCH_CLUSTER_ID,
    zimi_fields.switch.AUTO_OFF_ENABLE, data_types.Boolean, seconds > 0)
end

local function write_start_up_on_off(device, endpoint_id, value)
  if tonumber(value) == zimi_fields.PREF_NULL then
    -- null means "previous state"; the generated StartUpOnOff:write cannot build a null value
    local attr_id = clusters.OnOff.attributes.StartUpOnOff.ID
    device:send(cluster_base.write(device, endpoint_id, clusters.OnOff.ID, attr_id, nil, data_types.Null(nil)))
  else
    device:send(clusters.OnOff.attributes.StartUpOnOff:write(device, endpoint_id, tonumber(value)))
  end
end

local function write_changed_preferences(device, old_preferences)
  local preferences = device.preferences or {}
  -- as in the main driver, a preference that is new to the profile has no old value and is not written
  local function is_changed(name)
    return preferences[name] ~= nil and old_preferences[name] ~= nil and old_preferences[name] ~= preferences[name]
  end

  local matter_device = device
  local endpoint_id
  if device.network_type == device_lib.NETWORK_TYPE_CHILD then
    matter_device = device:get_parent_device()
    endpoint_id = tonumber(device.parent_assigned_child_key)
  else
    endpoint_id = switch_utils.find_default_endpoint(device)
    for _, pref in ipairs(zimi_fields.device_preferences) do
      if is_changed(pref.name) then
        write_attribute(device, zimi_fields.DEVICE_ENDPOINT, zimi_fields.DEVICE_CLUSTER_ID,
          pref.attribute, pref.data_type, preferences[pref.name])
      end
    end
  end

  if is_changed("autoOffTime") then
    write_auto_off_time(matter_device, endpoint_id, preferences.autoOffTime)
  end
  if is_changed("powerLock") then
    write_attribute(matter_device, endpoint_id, zimi_fields.SWITCH_CLUSTER_ID,
      zimi_fields.switch.POWER_LOCK_ENABLE, data_types.Boolean, preferences.powerLock)
  end
  if is_changed("startUpOnOff") then
    write_start_up_on_off(matter_device, endpoint_id, preferences.startUpOnOff)
  end
end


-- [[ CAPABILITY HANDLERS ]] --

local function handle_identify(driver, device, cmd)
  local endpoint_id = device:component_to_endpoint(cmd.component)
  device:send(clusters.Identify.server.commands.Identify(device, endpoint_id, zimi_fields.IDENTIFY_TIME_S))
end


-- [[ LIFECYCLE HANDLERS ]] --

local ZimiLifecycleHandlers = {}

function ZimiLifecycleHandlers.info_changed(driver, device, event, args)
  if not switch_utils.deep_equals(device.profile, args.old_st_store.profile, { ignore_functions = true }) then
    if device.network_type == device_lib.NETWORK_TYPE_MATTER then
      device:subscribe()
      button_cfg.configure_buttons(device,
        device:get_endpoints(clusters.Switch.ID, {feature_bitmap=clusters.Switch.types.SwitchFeature.MOMENTARY_SWITCH})
      )
    elseif device.network_type == device_lib.NETWORK_TYPE_CHILD then
      device:get_parent_device():subscribe() -- parent device required to send subscription requests
    end
  else
    -- a new profile can change preference defaults, which are not the user's choice, so write only without one
    write_changed_preferences(device, args.old_st_store.preferences or {})
  end

  if device.network_type == device_lib.NETWORK_TYPE_MATTER and
    device.matter_version.software ~= args.old_st_store.matter_version.software then
    device_cfg.match_profile(driver, device)
  end
end


-- [[ SUB-DRIVER TEMPLATE ]] --

local zimi_handler = {
  NAME = "Zimi Smarter Handler",
  lifecycle_handlers = {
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
