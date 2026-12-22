-- Copyright © 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

-- Zimi Smarter Switch and Smarter Power Point (VID 0x1522). Each output is a Mounted On/Off Control endpoint that is
-- also an Electrical Sensor, with PowerTopology TREE and an empty PartsList; each button is a Generic Switch endpoint.

local test = require "integration_test"
local capabilities = require "st.capabilities"
local clusters = require "st.matter.clusters"
local cluster_base = require "st.matter.cluster_base"
local data_types = require "st.matter.data_types"
local t_utils = require "integration_test.utils"
local version = require "version"
local fields = require "switch_utils.fields"

if version.api < 11 then
  clusters.ElectricalEnergyMeasurement = require "embedded_clusters.ElectricalEnergyMeasurement"
  clusters.ElectricalPowerMeasurement = require "embedded_clusters.ElectricalPowerMeasurement"
  clusters.PowerTopology = require "embedded_clusters.PowerTopology"
end
if version.api < 16 then
  clusters.Descriptor = require "embedded_clusters.Descriptor"
end

local DEVICE_CLUSTER_ID = 0x1522FC00
local SWITCH_CLUSTER_ID = 0x1522FC01

local BUTTON_FEATURES = clusters.Switch.types.SwitchFeature.MOMENTARY_SWITCH
  | clusters.Switch.types.SwitchFeature.MOMENTARY_SWITCH_RELEASE
  | clusters.Switch.types.SwitchFeature.MOMENTARY_SWITCH_LONG_PRESS
  | clusters.Switch.types.SwitchFeature.MOMENTARY_SWITCH_MULTI_PRESS

local function output_endpoint(ep)
  return {
    endpoint_id = ep,
    clusters = {
      { cluster_id = clusters.OnOff.ID, cluster_type = "SERVER", cluster_revision = 1, feature_map = 0 },
      { cluster_id = clusters.ElectricalPowerMeasurement.ID, cluster_type = "SERVER", feature_map = 2 },
      { cluster_id = clusters.ElectricalEnergyMeasurement.ID, cluster_type = "SERVER", feature_map = 5 }, -- IMPE | CUME
      { cluster_id = clusters.PowerTopology.ID, cluster_type = "SERVER", feature_map = 2 }, -- TREE
      { cluster_id = clusters.Identify.ID, cluster_type = "SERVER", feature_map = 0 },
      { cluster_id = SWITCH_CLUSTER_ID, cluster_type = "SERVER", feature_map = 0 },
    },
    device_types = {
      { device_type_id = 0x010F, device_type_revision = 1 }, -- Mounted On/Off Control
      { device_type_id = 0x010A, device_type_revision = 1 }, -- On/Off Plug-in Unit
      { device_type_id = 0x0510, device_type_revision = 1 }, -- Electrical Sensor
    },
  }
end

local function button_endpoint(ep)
  return {
    endpoint_id = ep,
    clusters = {
      { cluster_id = clusters.Switch.ID, cluster_type = "SERVER", feature_map = BUTTON_FEATURES },
      { cluster_id = clusters.Identify.ID, cluster_type = "SERVER", feature_map = 0 },
      { cluster_id = SWITCH_CLUSTER_ID, cluster_type = "SERVER", feature_map = 0 },
    },
    device_types = { { device_type_id = 0x000F, device_type_revision = 1 } }, -- Generic Switch
  }
end

local function zimi_device(product_id, label, profile, ...)
  local endpoints = {
    { endpoint_id = 0,
      clusters = {
        { cluster_id = clusters.Basic.ID, cluster_type = "SERVER" },
        { cluster_id = DEVICE_CLUSTER_ID, cluster_type = "SERVER", feature_map = 0 },
      },
      device_types = { { device_type_id = 0x0016, device_type_revision = 1 } } }, -- RootNode
  }
  for _, endpoint in ipairs({ ... }) do
    table.insert(endpoints, endpoint)
  end
  return test.mock_device.build_test_matter_device({
    label = label,
    profile = t_utils.get_profile_definition(profile),
    manufacturer_info = { vendor_id = 0x1522, product_id = product_id },
    matter_version = { hardware = 1, software = 1 },
    endpoints = endpoints,
  })
end

local function child_of(device, ep, profile)
  return test.mock_device.build_test_child_device({
    profile = t_utils.get_profile_definition(profile),
    device_network_id = string.format("%s:%d", device.id, ep),
    parent_device_id = device.id,
    parent_assigned_child_key = string.format("%d", ep),
  })
end

local SMSW6 = "Zimi Smarter Switch 6 Button"
-- default endpoints: outputs on 1 to 4, Generic Switch buttons on 5 and 6
local mock_smsw6 = zimi_device(0x1046, SMSW6, "zimi-2-button.yml",
  output_endpoint(1), output_endpoint(2), output_endpoint(3), output_endpoint(4),
  button_endpoint(5), button_endpoint(6))
local mock_smsw6_output2 = child_of(mock_smsw6, 2, "zimi-switch-child.yml")

local METERING = {
  clusters.OnOff.attributes.OnOff,
  clusters.ElectricalPowerMeasurement.attributes.ActivePower,
  clusters.ElectricalEnergyMeasurement.attributes.CumulativeEnergyImported,
  clusters.ElectricalEnergyMeasurement.attributes.PeriodicEnergyImported,
}
local BUTTONS = {
  clusters.Switch.server.events.InitialPress, clusters.Switch.server.events.LongPress,
  clusters.Switch.server.events.ShortRelease, clusters.Switch.server.events.MultiPressComplete,
}
local PARTS_LIST = { clusters.Descriptor.attributes.PartsList }

local function subscription(device, ...)
  local request
  for _, list in ipairs({ ... }) do
    for _, item in ipairs(list) do
      if request then
        request:merge(item:subscribe(device))
      else
        request = item:subscribe(device)
      end
    end
  end
  return request
end

-- a device that has just joined
local function joining(device, ...)
  local lists = { ... }
  return function()
    test.disable_startup_messages()
    test.mock_device.add_test_device(device)
    test.socket.device_lifecycle:__queue_receive({ device.id, "init" })
    test.socket.matter:__expect_send({ device.id, subscription(device, table.unpack(lists)) })
  end
end

-- a device whose profiling data is already stored, as after it joined; init runs only if given its subscription
local function joined(device, options)
  local component_map, child, subscribed = options.component_map, options.child, options.subscribed
  return function()
    test.disable_startup_messages()
    device:set_field(fields.profiling_data.POWER_TOPOLOGY,
      clusters.PowerTopology.types.Feature.TREE_TOPOLOGY, { persist = true })
    device:set_field(fields.profiling_data.BATTERY_SUPPORT, fields.battery_support.NO_BATTERY, { persist = true })
    device:set_field(fields.ELECTRICAL_TAGS .. "_1", "-power-energy-powerConsumption", { persist = true })
    if component_map then
      device:set_field(fields.COMPONENT_TO_ENDPOINT_MAP, component_map, { persist = true })
    end
    test.mock_device.add_test_device(device)
    if child then
      test.mock_device.add_test_device(child)
    end
    if subscribed then
      test.socket.device_lifecycle:__queue_receive({ device.id, "init" })
      test.socket.matter:__expect_send({ device.id, subscription(device, subscribed) })
    end
  end
end

local function empty_parts_lists(device, ...)
  for _, ep in ipairs({ ... }) do
    test.socket.matter:__queue_receive({ device.id,
      clusters.Descriptor.attributes.PartsList:build_test_report_data(device, ep, {}) })
  end
end

local function expect_child(device, label, profile, ep)
  device:expect_device_create({ type = "EDGE_CHILD", label = label, profile = profile,
    parent_device_id = device.id, parent_assigned_child_key = string.format("%d", ep) })
end

local function expect_max_press_reads(device, ...)
  for _, ep in ipairs({ ... }) do
    test.socket.matter:__expect_send({ device.id, clusters.Switch.attributes.MultiPressMax:read(device, ep) })
  end
end


-- [[ PROFILES ]] --

test.register_coroutine_test(
  "Smarter Switch 6 Button: buttons 5 and 6 share the main device, outputs 1 to 4 are metered children",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_smsw6.id, "doConfigure" })
    mock_smsw6:expect_metadata_update({ provisioning_state = "PROVISIONED" })
    test.wait_for_events()
    empty_parts_lists(mock_smsw6, 1, 2, 3, 4)
    for ep = 1, 4 do
      expect_child(mock_smsw6, SMSW6 .. " " .. ep, "zimi-switch-child", ep)
    end
    expect_max_press_reads(mock_smsw6, 5, 6)
    mock_smsw6:expect_metadata_update({ profile = "zimi-2-button" })
  end,
  { test_init = joining(mock_smsw6, BUTTONS, PARTS_LIST), min_api_version = 15 }
)

local mock_smsw1 = zimi_device(0x1041, "Zimi Smarter Switch 1 Button", "zimi-switch-parent.yml", output_endpoint(1))

test.register_coroutine_test(
  "Smarter Switch 1 Button: the single metered output is the main device, without children",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_smsw1.id, "doConfigure" })
    mock_smsw1:expect_metadata_update({ provisioning_state = "PROVISIONED" })
    test.wait_for_events()
    empty_parts_lists(mock_smsw1, 1)
    mock_smsw1:expect_metadata_update({ profile = "zimi-switch-parent" })
  end,
  { test_init = joining(mock_smsw1, METERING, PARTS_LIST), min_api_version = 15 }
)

local mock_smpp = zimi_device(0x1011, "Zimi Smarter Power Point", "zimi-outlet-parent.yml",
  output_endpoint(1), output_endpoint(2))

test.register_coroutine_test(
  "Smarter Power Point: socket 1 is the main device, socket 2 a child, both with the outlet profiles",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_smpp.id, "doConfigure" })
    mock_smpp:expect_metadata_update({ provisioning_state = "PROVISIONED" })
    test.wait_for_events()
    empty_parts_lists(mock_smpp, 1, 2)
    expect_child(mock_smpp, "Zimi Smarter Power Point 2", "zimi-outlet-child", 2)
    mock_smpp:expect_metadata_update({ profile = "zimi-outlet-parent" })
  end,
  { test_init = joining(mock_smpp, METERING, PARTS_LIST), min_api_version = 15 }
)

-- Endpoint types are chosen before commissioning, so every output can also be a Generic Switch
local mock_all_buttons = zimi_device(0x1046, SMSW6, "zimi-6-button.yml",
  button_endpoint(1), button_endpoint(2), button_endpoint(3), button_endpoint(4),
  button_endpoint(5), button_endpoint(6))

test.register_coroutine_test(
  "Six Generic Switch endpoints: all share the main device, without children",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_all_buttons.id, "doConfigure" })
    expect_max_press_reads(mock_all_buttons, 1, 2, 3, 4, 5, 6)
    mock_all_buttons:expect_metadata_update({ profile = "zimi-6-button" })
    mock_all_buttons:expect_metadata_update({ provisioning_state = "PROVISIONED" })
  end,
  { test_init = joining(mock_all_buttons, BUTTONS), min_api_version = 15 }
)

local mock_mixed = zimi_device(0x1044, "Zimi Smarter Switch 4 Button", "zimi-button.yml",
  output_endpoint(1), button_endpoint(2), output_endpoint(3), output_endpoint(4))

test.register_coroutine_test(
  "One Generic Switch between outputs: the button is the main device, the outputs are children",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_mixed.id, "doConfigure" })
    mock_mixed:expect_metadata_update({ provisioning_state = "PROVISIONED" })
    test.wait_for_events()
    empty_parts_lists(mock_mixed, 1, 3, 4)
    for num, ep in ipairs({ 1, 3, 4 }) do
      expect_child(mock_mixed, "Zimi Smarter Switch 4 Button " .. num, "zimi-switch-child", ep)
    end
    expect_max_press_reads(mock_mixed, 2)
    mock_mixed:expect_metadata_update({ profile = "zimi-button" })
  end,
  { test_init = joining(mock_mixed, BUTTONS, PARTS_LIST), min_api_version = 15 }
)

local mock_stock = zimi_device(0x1041, "Zimi Smarter Switch 1 Button",
  "switch-power-energy-powerConsumption.yml", output_endpoint(1))

test.register_coroutine_test(
  "A device that joined with a stock profile gets the Zimi profile when it is profiled again",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_stock.id, "driverSwitched" })
    mock_stock:expect_metadata_update({ profile = "zimi-switch-parent" })
    mock_stock:expect_metadata_update({ provisioning_state = "PROVISIONED" })
  end,
  { test_init = joined(mock_stock, {}), min_api_version = 15 }
)


-- [[ BUTTONS ]] --

local smsw6_joined = joined(mock_smsw6, { component_map = { main = 5, button2 = 6 }, subscribed = BUTTONS })
local smsw6_child_joined = joined(mock_smsw6, { child = mock_smsw6_output2 })

test.register_coroutine_test(
  "Presses on Generic Switch endpoints 5 and 6 reach components main and button2",
  function()
    local function pressed(ep, count)
      test.socket.matter:__queue_receive({ mock_smsw6.id,
        clusters.Switch.events.MultiPressComplete:build_test_event_report(mock_smsw6, ep,
          { previous_position = 0, total_number_of_presses_counted = count }) })
    end
    local function expect_event(component, event)
      test.socket.capability:__expect_send(mock_smsw6:generate_test_message(component, event({ state_change = true })))
    end
    pressed(5, 1)
    expect_event("main", capabilities.button.button.pushed)
    pressed(6, 2)
    expect_event("button2", capabilities.button.button.double)
    test.socket.matter:__queue_receive({ mock_smsw6.id,
      clusters.Switch.events.LongPress:build_test_event_report(mock_smsw6, 6, { new_position = 1 }) })
    expect_event("button2", capabilities.button.button.held)
  end,
  { test_init = smsw6_joined, min_api_version = 15 }
)

test.register_coroutine_test(
  "Push (momentary) on a button sends Identify for 5 s to that button's endpoint",
  function()
    for component, ep in pairs({ main = 5, button2 = 6 }) do
      test.socket.capability:__queue_receive({ mock_smsw6.id,
        { capability = "momentary", component = component, command = "push", args = {} } })
      test.socket.matter:__expect_send({ mock_smsw6.id, clusters.Identify.server.commands.Identify(mock_smsw6, ep, 5) })
      test.wait_for_events()
    end
  end,
  { test_init = smsw6_joined, min_api_version = 15 }
)

test.register_coroutine_test(
  "Push (momentary) on an output child sends Identify for 5 s to that output's endpoint",
  function()
    test.socket.capability:__queue_receive({ mock_smsw6_output2.id,
      { capability = "momentary", component = "main", command = "push", args = {} } })
    test.socket.matter:__expect_send({ mock_smsw6.id, clusters.Identify.server.commands.Identify(mock_smsw6, 2, 5) })
  end,
  { test_init = smsw6_child_joined, min_api_version = 15 }
)


-- [[ SETTINGS ]] --

local function expect_write(device, ep, cluster_id, attr_id, data)
  test.socket.matter:__expect_send({ device.id, cluster_base.write(device, ep, cluster_id, attr_id, nil, data) })
end

test.register_coroutine_test(
  "Device-wide settings on the main device write the device settings cluster on endpoint 0",
  function()
    test.socket.device_lifecycle:__queue_receive(mock_smsw6:generate_info_changed({
      preferences = { ledMode = "1", minBrightness = 10, globalOnColor = "9" },
    }))
    expect_write(mock_smsw6, 0, DEVICE_CLUSTER_ID, 0x0020, data_types.validate_or_build_type(9, data_types.Uint8))
    expect_write(mock_smsw6, 0, DEVICE_CLUSTER_ID, 0x0010, data_types.validate_or_build_type(1, data_types.Uint8))
    expect_write(mock_smsw6, 0, DEVICE_CLUSTER_ID, 0x0012, data_types.validate_or_build_type(10, data_types.Uint8))
  end,
  { test_init = smsw6_joined, min_api_version = 15 }
)

test.register_coroutine_test(
  "Output settings on a main device that is an output write the Switch cluster on its endpoint",
  function()
    test.socket.device_lifecycle:__queue_receive(mock_smsw1:generate_info_changed({
      preferences = { powerLock = true },
    }))
    expect_write(mock_smsw1, 1, SWITCH_CLUSTER_ID, 0x0010, data_types.validate_or_build_type(true, data_types.Boolean))
  end,
  { test_init = joined(mock_smsw1, { subscribed = METERING }), min_api_version = 15 }
)

test.register_coroutine_test(
  "Output settings on a child write the Switch cluster on that child's endpoint",
  function()
    -- preferences that appear for the first time (new profile) are not written: the device keeps its own values
    test.socket.device_lifecycle:__queue_receive(mock_smsw6_output2:generate_info_changed({
      preferences = { powerLock = false, autoOffTime = 0, startUpOnOff = "255" },
    }))
    test.wait_for_events()
    test.socket.device_lifecycle:__queue_receive(mock_smsw6_output2:generate_info_changed({
      preferences = { powerLock = true, autoOffTime = "30", startUpOnOff = "1" },
    }))
    expect_write(mock_smsw6, 2, SWITCH_CLUSTER_ID, 0x0012, data_types.validate_or_build_type(30, data_types.Uint32))
    expect_write(mock_smsw6, 2, SWITCH_CLUSTER_ID, 0x0011, data_types.validate_or_build_type(true, data_types.Boolean))
    expect_write(mock_smsw6, 2, SWITCH_CLUSTER_ID, 0x0010, data_types.validate_or_build_type(true, data_types.Boolean))
    test.socket.matter:__expect_send({ mock_smsw6.id, clusters.OnOff.attributes.StartUpOnOff:write(mock_smsw6, 2, 1) })
    test.wait_for_events()
    test.socket.device_lifecycle:__queue_receive(mock_smsw6_output2:generate_info_changed({
      preferences = { powerLock = true, autoOffTime = "30", startUpOnOff = "255" }, -- Last State
    }))
    expect_write(mock_smsw6, 2, clusters.OnOff.ID, clusters.OnOff.attributes.StartUpOnOff.ID, data_types.Null(nil))
  end,
  { test_init = smsw6_child_joined, min_api_version = 15 }
)

test.register_coroutine_test(
  "A profile change re-subscribes but writes no settings, even when preference values differ",
  function()
    -- the new profile has the same capabilities, so the same subscription; any WRITE would be an unexpected message
    test.socket.device_lifecycle:__queue_receive(mock_smsw1:generate_info_changed({
      profile = t_utils.get_profile_definition("zimi-outlet-parent.yml"),
      preferences = { ledMode = "1", minBrightness = 30, powerLock = true },
    }))
    test.socket.matter:__expect_send({ mock_smsw1.id, subscription(mock_smsw1, METERING, PARTS_LIST) })
  end,
  { test_init = joining(mock_smsw1, METERING, PARTS_LIST), min_api_version = 15 }
)

test.run_registered_tests()
