-- Copyright © 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

-- Zimi Smarter Switch 6 Button (VID 0x1522 PID 0x1046): four Mounted On/Off Control endpoints, each also an
-- Electrical Sensor with PowerTopology TREE and an empty PartsList, and two Generic Switch endpoints.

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
-- set by the sub-driver in doConfigure; devices configured before (generic handling) keep the main driver layout
local ZIMI_LAYOUT = "__zimi_layout"

local BUTTON_FEATURES = clusters.Switch.types.SwitchFeature.MOMENTARY_SWITCH
  | clusters.Switch.types.SwitchFeature.MOMENTARY_SWITCH_RELEASE
  | clusters.Switch.types.SwitchFeature.MOMENTARY_SWITCH_LONG_PRESS
  | clusters.Switch.types.SwitchFeature.MOMENTARY_SWITCH_MULTI_PRESS

-- each output endpoint: Mounted On/Off Control, On/Off Plug-in Unit, Electrical Sensor
local DEVICE_TYPES = { 0x010F, 0x010A }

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
      { device_type_id = DEVICE_TYPES[1], device_type_revision = 1 },
      { device_type_id = DEVICE_TYPES[2], device_type_revision = 1 },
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

local mock_device = test.mock_device.build_test_matter_device({
  label = "Zimi Smarter Switch 6 Button",
  profile = t_utils.get_profile_definition("zimi-switch-parent.yml"),
  manufacturer_info = { vendor_id = 0x1522, product_id = 0x1046 },
  endpoints = {
    {
      endpoint_id = 0,
      clusters = {
        { cluster_id = clusters.Basic.ID, cluster_type = "SERVER" },
        { cluster_id = DEVICE_CLUSTER_ID, cluster_type = "SERVER", feature_map = 0 },
      },
      device_types = { { device_type_id = 0x0016, device_type_revision = 1 } }, -- RootNode
    },
    output_endpoint(1), output_endpoint(2), output_endpoint(3), output_endpoint(4),
    button_endpoint(5), button_endpoint(6),
  },
})

local mock_output_child = test.mock_device.build_test_child_device({
  profile = t_utils.get_profile_definition("zimi-switch-child.yml"),
  device_network_id = string.format("%s:%d", mock_device.id, 2),
  parent_device_id = mock_device.id,
  parent_assigned_child_key = string.format("%d", 2),
})

local PARENT_ONLY_SUBSCRIPTION = {
  clusters.OnOff.attributes.OnOff,
  clusters.ElectricalPowerMeasurement.attributes.ActivePower,
  clusters.ElectricalEnergyMeasurement.attributes.CumulativeEnergyImported,
  clusters.ElectricalEnergyMeasurement.attributes.PeriodicEnergyImported,
  clusters.Descriptor.attributes.PartsList,
}

local function build_subscribe(list)
  local request = list[1]:subscribe(mock_device)
  for i, item in ipairs(list) do
    if i > 1 then request:merge(item:subscribe(mock_device)) end
  end
  return request
end

local function test_init_parent_only()
  test.disable_startup_messages()
  mock_device:set_field(ZIMI_LAYOUT, true, { persist = true })
  test.mock_device.add_test_device(mock_device)
  test.socket.device_lifecycle:__queue_receive({ mock_device.id, "init" })
  test.socket.matter:__expect_send({ mock_device.id, build_subscribe(PARENT_ONLY_SUBSCRIPTION) })
end

local function test_init_with_child()
  -- no parent init here: its subscription would also list the child's attributes, in no fixed order
  test.disable_startup_messages()
  mock_device:set_field(ZIMI_LAYOUT, true, { persist = true })
  test.mock_device.add_test_device(mock_device)
  test.mock_device.add_test_device(mock_output_child)
end

test.register_coroutine_test(
  "Smarter Switch 6 Button: endpoint 1 is the parent; every other output and button is a child named by endpoint, each output metered",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_device.id, "doConfigure" })
    mock_device:expect_metadata_update({ provisioning_state = "PROVISIONED" })
    test.wait_for_events()
    for ep = 1, 4 do
      test.socket.matter:__queue_receive({ mock_device.id, clusters.Descriptor.attributes.PartsList:build_test_report_data(mock_device, ep, {}) })
    end
    for ep = 2, 6 do
      mock_device:expect_device_create({
        type = "EDGE_CHILD",
        label = string.format("Zimi Smarter Switch 6 Button %d", ep),
        profile = ep <= 4 and "zimi-switch-child" or "zimi-button-child",
        parent_device_id = mock_device.id,
        parent_assigned_child_key = string.format("%d", ep),
      })
    end
    test.socket.matter:__expect_send({ mock_device.id, clusters.Switch.attributes.MultiPressMax:read(mock_device, 5) })
    test.socket.matter:__expect_send({ mock_device.id, clusters.Switch.attributes.MultiPressMax:read(mock_device, 6) })
    mock_device:expect_metadata_update({ profile = "zimi-switch-parent" })
  end,
  { test_init = test_init_parent_only, min_api_version = 15 }
)

local function expect_write(ep, cluster_id, attr_id, data)
  test.socket.matter:__expect_send({ mock_device.id, cluster_base.write(mock_device, ep, cluster_id, attr_id, nil, data) })
end

test.register_coroutine_test(
  "Device-wide settings on the parent write the device settings cluster on endpoint 0",
  function()
    test.socket.device_lifecycle:__queue_receive(mock_device:generate_info_changed({
      preferences = { ledMode = "1", minBrightness = 10, globalOnColor = "9" },
    }))
    expect_write(0, DEVICE_CLUSTER_ID, 0x0020, data_types.validate_or_build_type(9, data_types.Uint8))
    expect_write(0, DEVICE_CLUSTER_ID, 0x0010, data_types.validate_or_build_type(1, data_types.Uint8))
    expect_write(0, DEVICE_CLUSTER_ID, 0x0012, data_types.validate_or_build_type(10, data_types.Uint8))
  end,
  { test_init = test_init_parent_only, min_api_version = 15 }
)

test.register_coroutine_test(
  "Per-output settings on the parent write the Switch cluster on endpoint 1",
  function()
    test.socket.device_lifecycle:__queue_receive(mock_device:generate_info_changed({ preferences = { powerLock = true } }))
    expect_write(1, SWITCH_CLUSTER_ID, 0x0010, data_types.validate_or_build_type(true, data_types.Boolean))
  end,
  { test_init = test_init_parent_only, min_api_version = 15 }
)

test.register_coroutine_test(
  "Per-output settings on a child write the Switch cluster on that child's endpoint",
  function()
    -- preferences that appear for the first time (new profile) are not written: the device keeps its own values
    test.socket.device_lifecycle:__queue_receive(mock_output_child:generate_info_changed({
      preferences = { powerLock = false, autoOffTime = 0, onColor = "3", startUpOnOff = "255" },
    }))
    test.wait_for_events()
    test.socket.device_lifecycle:__queue_receive(mock_output_child:generate_info_changed({
      preferences = { powerLock = true, autoOffTime = "30", onColor = "255", startUpOnOff = "1" },
    }))
    expect_write(2, SWITCH_CLUSTER_ID, 0x0020, data_types.Null(nil))
    expect_write(2, SWITCH_CLUSTER_ID, 0x0012, data_types.validate_or_build_type(30, data_types.Uint32))
    expect_write(2, SWITCH_CLUSTER_ID, 0x0011, data_types.validate_or_build_type(true, data_types.Boolean))
    expect_write(2, SWITCH_CLUSTER_ID, 0x0010, data_types.validate_or_build_type(true, data_types.Boolean))
    test.socket.matter:__expect_send({ mock_device.id, clusters.OnOff.attributes.StartUpOnOff:write(mock_device, 2, 1) })
  end,
  { test_init = test_init_with_child, min_api_version = 15 }
)

-- [[ Generic Switch endpoints: parent and children ]] --

local function button_child(ep)
  return test.mock_device.build_test_child_device({
    profile = t_utils.get_profile_definition("zimi-button-child.yml"),
    device_network_id = string.format("%s:%d", mock_device.id, ep),
    parent_device_id = mock_device.id,
    parent_assigned_child_key = string.format("%d", ep),
  })
end
local mock_button5, mock_button6 = button_child(5), button_child(6)

-- parent already profiled (fields persisted as on a hub) with its two button children present at init
local function test_init_with_buttons()
  test.disable_startup_messages()
  mock_device:set_field(ZIMI_LAYOUT, true, { persist = true })
  mock_device:set_field(fields.IS_PARENT_CHILD_DEVICE, true, { persist = true })
  mock_device:set_field(fields.COMPONENT_TO_ENDPOINT_MAP, { main = 1 }, { persist = true })
  mock_device:set_field(fields.profiling_data.POWER_TOPOLOGY, 2, { persist = true })
  mock_device:set_field(fields.profiling_data.BATTERY_SUPPORT, fields.battery_support.NO_BATTERY, { persist = true })
  test.mock_device.add_test_device(mock_device)
  test.mock_device.add_test_device(mock_button5)
  test.mock_device.add_test_device(mock_button6)
  test.socket.device_lifecycle:__queue_receive({ mock_device.id, "init" })
  test.socket.matter:__expect_send({ mock_device.id, build_subscribe({
    clusters.OnOff.attributes.OnOff,
    clusters.ElectricalPowerMeasurement.attributes.ActivePower,
    clusters.ElectricalEnergyMeasurement.attributes.CumulativeEnergyImported,
    clusters.ElectricalEnergyMeasurement.attributes.PeriodicEnergyImported,
    clusters.Switch.server.events.InitialPress, clusters.Switch.server.events.LongPress,
    clusters.Switch.server.events.ShortRelease, clusters.Switch.server.events.MultiPressComplete,
  }) })
end

test.register_coroutine_test(
  "Smarter Switch 6 Button: presses on Generic Switch endpoints 5 and 6 reach button children Switch 5 and Switch 6",
  function()
    test.socket.matter:__queue_receive({ mock_device.id,
      clusters.Switch.events.MultiPressComplete:build_test_event_report(mock_device, 5, { previous_position = 0, total_number_of_presses_counted = 1 }) })
    test.socket.capability:__expect_send(mock_button5:generate_test_message("main", capabilities.button.button.pushed({ state_change = true })))
    test.socket.matter:__queue_receive({ mock_device.id,
      clusters.Switch.events.MultiPressComplete:build_test_event_report(mock_device, 6, { previous_position = 0, total_number_of_presses_counted = 2 }) })
    test.socket.capability:__expect_send(mock_button6:generate_test_message("main", capabilities.button.button.double({ state_change = true })))
    test.socket.matter:__queue_receive({ mock_device.id,
      clusters.Switch.events.LongPress:build_test_event_report(mock_device, 5, { new_position = 1 }) })
    test.socket.capability:__expect_send(mock_button5:generate_test_message("main", capabilities.button.button.held({ state_change = true })))
  end,
  { test_init = test_init_with_buttons, min_api_version = 15 }
)

test.register_coroutine_test(
  "Push (momentary) sends Identify for 5 s to the endpoint the parent or child stands for",
  function()
    test.socket.capability:__queue_receive({ mock_device.id,
      { capability = "momentary", component = "main", command = "push", args = {} } })
    test.socket.matter:__expect_send({ mock_device.id, clusters.Identify.server.commands.Identify(mock_device, 1, 5) })
    test.wait_for_events()
    test.socket.capability:__queue_receive({ mock_button5.id,
      { capability = "momentary", component = "main", command = "push", args = {} } })
    test.socket.matter:__expect_send({ mock_device.id, clusters.Identify.server.commands.Identify(mock_device, 5, 5) })
  end,
  { test_init = test_init_with_buttons, min_api_version = 15 }
)

-- A Zimi switch whose endpoint 1 is a button: buttons on 1 and 2, one unmetered output on 3
local mock_buttons_first = test.mock_device.build_test_matter_device({
  label = "Zimi Smarter Switch 6 Button",
  profile = t_utils.get_profile_definition("zimi-button-parent.yml"),
  manufacturer_info = { vendor_id = 0x1522, product_id = 0x1046 },
  endpoints = {
    { endpoint_id = 0, clusters = { { cluster_id = clusters.Basic.ID, cluster_type = "SERVER" } },
      device_types = { { device_type_id = 0x0016, device_type_revision = 1 } } },
    button_endpoint(1), button_endpoint(2),
    { endpoint_id = 3, clusters = { { cluster_id = clusters.OnOff.ID, cluster_type = "SERVER", cluster_revision = 1, feature_map = 0 },
      { cluster_id = clusters.Identify.ID, cluster_type = "SERVER", feature_map = 0 } },
      device_types = { { device_type_id = 0x010F, device_type_revision = 1 } } },
  },
})

local function test_init_buttons_first()
  test.disable_startup_messages()
  test.mock_device.add_test_device(mock_buttons_first)
  test.socket.device_lifecycle:__queue_receive({ mock_buttons_first.id, "init" })
  local request = clusters.Switch.server.events.InitialPress:subscribe(mock_buttons_first)
  for _, e in ipairs({ clusters.Switch.server.events.LongPress, clusters.Switch.server.events.ShortRelease, clusters.Switch.server.events.MultiPressComplete }) do
    request:merge(e:subscribe(mock_buttons_first))
  end
  test.socket.matter:__expect_send({ mock_buttons_first.id, request })
end

test.register_coroutine_test(
  "Button on endpoint 1: parent is a button with the device settings, endpoint 2 a button child, endpoint 3 an output child; presses on 1 stay on the parent",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_buttons_first.id, "doConfigure" })
    mock_buttons_first:expect_device_create({ type = "EDGE_CHILD", label = "Zimi Smarter Switch 6 Button 2", profile = "zimi-button-child",
      parent_device_id = mock_buttons_first.id, parent_assigned_child_key = "2" })
    mock_buttons_first:expect_device_create({ type = "EDGE_CHILD", label = "Zimi Smarter Switch 6 Button 3", profile = "switch-binary",
      parent_device_id = mock_buttons_first.id, parent_assigned_child_key = "3" })
    test.socket.matter:__expect_send({ mock_buttons_first.id, clusters.Switch.attributes.MultiPressMax:read(mock_buttons_first, 1) })
    test.socket.matter:__expect_send({ mock_buttons_first.id, clusters.Switch.attributes.MultiPressMax:read(mock_buttons_first, 2) })
    mock_buttons_first:expect_metadata_update({ profile = "zimi-button-parent" })
    mock_buttons_first:expect_metadata_update({ provisioning_state = "PROVISIONED" })
    test.wait_for_events()
    test.socket.matter:__queue_receive({ mock_buttons_first.id,
      clusters.Switch.events.MultiPressComplete:build_test_event_report(mock_buttons_first, 1, { previous_position = 0, total_number_of_presses_counted = 1 }) })
    test.socket.capability:__expect_send(mock_buttons_first:generate_test_message("main", capabilities.button.button.pushed({ state_change = true })))
  end,
  { test_init = test_init_buttons_first, min_api_version = 15 }
)

-- Zimi Smarter Switch 1 Button (PID 0x1041): one metered output, no buttons
local mock_smsw1 = test.mock_device.build_test_matter_device({
  label = "Zimi Smarter Switch 1 Button",
  profile = t_utils.get_profile_definition("zimi-switch-parent.yml"),
  manufacturer_info = { vendor_id = 0x1522, product_id = 0x1041 },
  endpoints = {
    { endpoint_id = 0, clusters = { { cluster_id = clusters.Basic.ID, cluster_type = "SERVER" },
      { cluster_id = DEVICE_CLUSTER_ID, cluster_type = "SERVER", feature_map = 0 } },
      device_types = { { device_type_id = 0x0016, device_type_revision = 1 } } },
    output_endpoint(1),
  },
})

local function test_init_smsw1()
  test.disable_startup_messages()
  test.mock_device.add_test_device(mock_smsw1)
  test.socket.device_lifecycle:__queue_receive({ mock_smsw1.id, "init" })
  local list = PARENT_ONLY_SUBSCRIPTION
  local request = list[1]:subscribe(mock_smsw1)
  for i = 2, #list do request:merge(list[i]:subscribe(mock_smsw1)) end
  test.socket.matter:__expect_send({ mock_smsw1.id, request })
end

test.register_coroutine_test(
  "Smarter Switch 1 Button: the single metered output is the parent, with device and output settings and no children",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_smsw1.id, "doConfigure" })
    mock_smsw1:expect_metadata_update({ provisioning_state = "PROVISIONED" })
    test.wait_for_events()
    test.socket.matter:__queue_receive({ mock_smsw1.id, clusters.Descriptor.attributes.PartsList:build_test_report_data(mock_smsw1, 1, {}) })
    mock_smsw1:expect_metadata_update({ profile = "zimi-switch-parent" })
  end,
  { test_init = test_init_smsw1, min_api_version = 15 }
)

test.register_coroutine_test(
  "A profile change re-subscribes but writes no settings, even when preference values differ",
  function()
    -- the new profile has the same capabilities, so the same subscription; any WRITE would be an unexpected message
    test.socket.device_lifecycle:__queue_receive(mock_smsw1:generate_info_changed({
      profile = t_utils.get_profile_definition("zimi-outlet-parent.yml"),
      preferences = { ledMode = "1", minBrightness = 30, powerLock = true },
    }))
    local list = PARENT_ONLY_SUBSCRIPTION
    local request = list[1]:subscribe(mock_smsw1)
    for i = 2, #list do request:merge(list[i]:subscribe(mock_smsw1)) end
    test.socket.matter:__expect_send({ mock_smsw1.id, request })
  end,
  { test_init = test_init_smsw1, min_api_version = 15 }
)

-- Endpoint types are chosen before commissioning, so every output can also be a Generic Switch
local mock_all_buttons = test.mock_device.build_test_matter_device({
  label = "Zimi Smarter Switch 6 Button",
  profile = t_utils.get_profile_definition("zimi-button-parent.yml"),
  manufacturer_info = { vendor_id = 0x1522, product_id = 0x1046 },
  endpoints = {
    { endpoint_id = 0, clusters = { { cluster_id = clusters.Basic.ID, cluster_type = "SERVER" },
      { cluster_id = DEVICE_CLUSTER_ID, cluster_type = "SERVER", feature_map = 0 } },
      device_types = { { device_type_id = 0x0016, device_type_revision = 1 } } },
    button_endpoint(1), button_endpoint(2), button_endpoint(3), button_endpoint(4), button_endpoint(5), button_endpoint(6),
  },
})

local function test_init_all_buttons()
  test.disable_startup_messages()
  test.mock_device.add_test_device(mock_all_buttons)
  test.socket.device_lifecycle:__queue_receive({ mock_all_buttons.id, "init" })
  local request = clusters.Switch.server.events.InitialPress:subscribe(mock_all_buttons)
  for _, e in ipairs({ clusters.Switch.server.events.LongPress, clusters.Switch.server.events.ShortRelease, clusters.Switch.server.events.MultiPressComplete }) do
    request:merge(e:subscribe(mock_all_buttons))
  end
  test.socket.matter:__expect_send({ mock_all_buttons.id, request })
end

test.register_coroutine_test(
  "Six Generic Switch endpoints: endpoint 1 is the main button device with the device settings, 2 to 6 are button children",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_all_buttons.id, "doConfigure" })
    for ep = 2, 6 do
      mock_all_buttons:expect_device_create({ type = "EDGE_CHILD", label = string.format("Zimi Smarter Switch 6 Button %d", ep),
        profile = "zimi-button-child", parent_device_id = mock_all_buttons.id, parent_assigned_child_key = string.format("%d", ep) })
    end
    for ep = 1, 6 do
      test.socket.matter:__expect_send({ mock_all_buttons.id, clusters.Switch.attributes.MultiPressMax:read(mock_all_buttons, ep) })
    end
    mock_all_buttons:expect_metadata_update({ profile = "zimi-button-parent" })
    mock_all_buttons:expect_metadata_update({ provisioning_state = "PROVISIONED" })
  end,
  { test_init = test_init_all_buttons, min_api_version = 15 }
)

-- Outputs on endpoints 1 and 3, Generic Switch buttons on 2, 4, 5 and 6
local mock_mixed = test.mock_device.build_test_matter_device({
  label = "Zimi Smarter Switch 6 Button",
  profile = t_utils.get_profile_definition("zimi-switch-parent.yml"),
  manufacturer_info = { vendor_id = 0x1522, product_id = 0x1046 },
  endpoints = {
    { endpoint_id = 0, clusters = { { cluster_id = clusters.Basic.ID, cluster_type = "SERVER" },
      { cluster_id = DEVICE_CLUSTER_ID, cluster_type = "SERVER", feature_map = 0 } },
      device_types = { { device_type_id = 0x0016, device_type_revision = 1 } } },
    output_endpoint(1), button_endpoint(2), output_endpoint(3), button_endpoint(4), button_endpoint(5), button_endpoint(6),
  },
})

local function test_init_mixed()
  test.disable_startup_messages()
  test.mock_device.add_test_device(mock_mixed)
  test.socket.device_lifecycle:__queue_receive({ mock_mixed.id, "init" })
  local list = PARENT_ONLY_SUBSCRIPTION
  local request = list[1]:subscribe(mock_mixed)
  for i = 2, #list do request:merge(list[i]:subscribe(mock_mixed)) end
  test.socket.matter:__expect_send({ mock_mixed.id, request })
end

test.register_coroutine_test(
  "Outputs on 1 and 3, buttons on 2, 4, 5 and 6: endpoint 1 is the main output, 3 a metered output child, the rest button children",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_mixed.id, "doConfigure" })
    mock_mixed:expect_metadata_update({ provisioning_state = "PROVISIONED" })
    test.wait_for_events()
    for _, ep in ipairs({ 1, 3 }) do
      test.socket.matter:__queue_receive({ mock_mixed.id, clusters.Descriptor.attributes.PartsList:build_test_report_data(mock_mixed, ep, {}) })
    end
    for ep = 2, 6 do
      mock_mixed:expect_device_create({ type = "EDGE_CHILD", label = string.format("Zimi Smarter Switch 6 Button %d", ep),
        profile = ep == 3 and "zimi-switch-child" or "zimi-button-child",
        parent_device_id = mock_mixed.id, parent_assigned_child_key = string.format("%d", ep) })
    end
    for _, ep in ipairs({ 2, 4, 5, 6 }) do
      test.socket.matter:__expect_send({ mock_mixed.id, clusters.Switch.attributes.MultiPressMax:read(mock_mixed, ep) })
    end
    mock_mixed:expect_metadata_update({ profile = "zimi-switch-parent" })
  end,
  { test_init = test_init_mixed, min_api_version = 15 }
)

test.register_coroutine_test(
  "A button child's doConfigure reads MultiPressMax for its own endpoint",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_button5.id, "doConfigure" })
    -- as in the main driver, the child subscribes once through its parent
    test.socket.matter:__expect_send({ mock_device.id, build_subscribe({
      clusters.OnOff.attributes.OnOff,
      clusters.ElectricalPowerMeasurement.attributes.ActivePower,
      clusters.ElectricalEnergyMeasurement.attributes.CumulativeEnergyImported,
      clusters.ElectricalEnergyMeasurement.attributes.PeriodicEnergyImported,
      clusters.Switch.server.events.InitialPress, clusters.Switch.server.events.LongPress,
      clusters.Switch.server.events.ShortRelease, clusters.Switch.server.events.MultiPressComplete,
    }) })
    test.socket.matter:__expect_send({ mock_device.id, clusters.Switch.attributes.MultiPressMax:read(mock_device, 5) })
    mock_button5:expect_metadata_update({ provisioning_state = "PROVISIONED" })
  end,
  { test_init = test_init_with_buttons, min_api_version = 15 }
)

test.register_coroutine_test(
  "MultiPressMax on a button endpoint gives that button child its supported values",
  function()
    test.socket.matter:__queue_receive({ mock_device.id, clusters.Switch.attributes.MultiPressMax:build_test_report_data(mock_device, 6, 2) })
    test.socket.capability:__expect_send(mock_button6:generate_test_message("main",
      capabilities.button.supportedButtonValues({ "pushed", "double", "held" }, { visibility = { displayed = false } })))
  end,
  { test_init = test_init_with_buttons, min_api_version = 15 }
)

-- A Smarter Switch 1 Button whose profiling data is already stored (as after it joined)
local function smsw1_mock()
  return test.mock_device.build_test_matter_device({
    label = "Zimi Smarter Switch 1 Button",
    profile = t_utils.get_profile_definition("switch-binary.yml"),
    manufacturer_info = { vendor_id = 0x1522, product_id = 0x1041 },
    endpoints = {
      { endpoint_id = 0, clusters = { { cluster_id = clusters.Basic.ID, cluster_type = "SERVER" },
        { cluster_id = DEVICE_CLUSTER_ID, cluster_type = "SERVER", feature_map = 0 } },
        device_types = { { device_type_id = 0x0016, device_type_revision = 1 } } },
      output_endpoint(1),
    },
  })
end
local mock_smsw1_zimi, mock_smsw1_legacy = smsw1_mock(), smsw1_mock()

local function init_profiled(device, zimi_layout)
  return function()
    test.disable_startup_messages()
    if zimi_layout then device:set_field(ZIMI_LAYOUT, true, { persist = true }) end
    device:set_field(fields.profiling_data.POWER_TOPOLOGY, clusters.PowerTopology.types.Feature.TREE_TOPOLOGY, { persist = true })
    device:set_field(fields.profiling_data.BATTERY_SUPPORT, fields.battery_support.NO_BATTERY, { persist = true })
    device:set_field(fields.ELECTRICAL_TAGS .. "_1", "-power-energy-powerConsumption", { persist = true })
    test.mock_device.add_test_device(device)
  end
end

test.register_coroutine_test(
  "Driver switch: a device set up by the Zimi sub-driver is profiled with the Zimi layout",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_smsw1_zimi.id, "driverSwitched" })
    mock_smsw1_zimi:expect_metadata_update({ profile = "zimi-switch-parent" })
    mock_smsw1_zimi:expect_metadata_update({ provisioning_state = "PROVISIONED" })
  end,
  { test_init = init_profiled(mock_smsw1_zimi, true), min_api_version = 15 }
)

test.register_coroutine_test(
  "Driver switch: a device that joined under the generic handling keeps the main driver's profiling",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_smsw1_legacy.id, "driverSwitched" })
    mock_smsw1_legacy:expect_metadata_update({ profile = "switch-power-energy-powerConsumption" })
    mock_smsw1_legacy:expect_metadata_update({ provisioning_state = "PROVISIONED" })
  end,
  { test_init = init_profiled(mock_smsw1_legacy, false), min_api_version = 15 }
)

test.run_registered_tests()
