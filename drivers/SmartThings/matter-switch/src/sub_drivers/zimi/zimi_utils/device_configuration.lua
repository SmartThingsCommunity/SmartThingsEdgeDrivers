-- Copyright © 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

-- Profile matching for Zimi devices, called from DeviceConfiguration.match_profile (vendor override needs_zimi_subdriver).
-- Endpoint 1 (the lowest output or button endpoint, see utils.find_default_endpoint) is the main device. Every other
-- output and every Generic Switch button is a child device, so each output has its own switch, power and energy, and
-- each button its own tile and settings. The main profile also carries the device-wide settings.

local clusters = require "st.matter.clusters"
local fields = require "switch_utils.fields"
local switch_utils = require "switch_utils.utils"
local cfg = require "switch_utils.device_configuration"
local zimi_fields = require "sub_drivers.zimi.zimi_utils.fields"

local ZimiDeviceConfiguration = {}

function ZimiDeviceConfiguration.button_endpoints(device)
  local eps = device:get_endpoints(clusters.Switch.ID, {feature_bitmap = clusters.Switch.types.SwitchFeature.MOMENTARY_SWITCH})
  table.sort(eps)
  return eps
end

--- every output (OnOff) and Generic Switch button endpoint, sorted
function ZimiDeviceConfiguration.output_and_button_endpoints(device)
  local eps = device:get_endpoints(clusters.OnOff.ID)
  for _, ep in ipairs(ZimiDeviceConfiguration.button_endpoints(device)) do
    if not switch_utils.tbl_contains(eps, ep) then table.insert(eps, ep) end
  end
  table.sort(eps)
  return eps
end

--- Only devices configured by this sub-driver use the Zimi layout. A device that joined earlier under the generic
--- handling keeps the main driver's layout when it is re-profiled, so it is never left with stale children.
function ZimiDeviceConfiguration.uses_zimi_layout(device)
  return device:get_field(zimi_fields.ZIMI_LAYOUT) == true
end

--- the main endpoint of the Zimi layout (the lowest output or button endpoint), nil for other devices
function ZimiDeviceConfiguration.main_endpoint(device)
  if not ZimiDeviceConfiguration.uses_zimi_layout(device) then return nil end
  for _, ep in ipairs(ZimiDeviceConfiguration.output_and_button_endpoints(device)) do
    if ep ~= 0 then return ep end
  end
  return nil
end

local function output_profiles(device)
  local product_id = device.manufacturer_info and device.manufacturer_info.product_id
  return zimi_fields.POWER_POINT_PRODUCT_IDS[product_id] and zimi_fields.profiles.outlet or zimi_fields.profiles.switch
end

--- @param device table the main (parent) device
function ZimiDeviceConfiguration.assign_profile_for_endpoint(device, ep_id, is_child_device)
  local role = is_child_device and "child" or "parent"
  if switch_utils.tbl_contains(ZimiDeviceConfiguration.button_endpoints(device), ep_id) then
    return zimi_fields.profiles.button[role]
  end
  -- an output with an Electrical Sensor gets the Zimi output profile (switch, power, energy and the Zimi settings)
  if switch_utils.get_field_for_endpoint(device, fields.ELECTRICAL_TAGS, ep_id) then
    return output_profiles(device)[role]
  end
  return cfg.SwitchCfg.assign_profile_for_onoff_ep(device, ep_id, is_child_device)
end

function ZimiDeviceConfiguration.match_profile(driver, device)
  local main_ep = ZimiDeviceConfiguration.main_endpoint(device)
  local button_eps = ZimiDeviceConfiguration.button_endpoints(device)
  local eps = ZimiDeviceConfiguration.output_and_button_endpoints(device)

  cfg.ChildCfg.create_or_update_child_devices(driver, device, eps, main_ep, ZimiDeviceConfiguration.assign_profile_for_endpoint)
  -- the main device shows only its own endpoint; every other endpoint is reached through its child
  device:set_field(fields.COMPONENT_TO_ENDPOINT_MAP, { main = main_ep }, { persist = true })
  if #button_eps > 0 then
    cfg.ButtonCfg.configure_buttons(device, button_eps)
  end
  device:try_update_metadata({ profile = ZimiDeviceConfiguration.assign_profile_for_endpoint(device, main_ep, false) })
end

return ZimiDeviceConfiguration
