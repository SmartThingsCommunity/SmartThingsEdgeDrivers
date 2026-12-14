-- Copyright 2025 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0


local test = require "integration_test"
test.set_rpc_version(6)
local t_utils = require "integration_test.utils"
local capabilities = require "st.capabilities"
local clusters = require "st.matter.clusters"

-- A refrigerator with a single cabinet has no component-to-endpoint map, so the main component must be
-- resolved to the temperature controlled cabinet endpoint (the one with the mode cluster), which is deliberately
-- not the default endpoint (1), as on bridged devices. The Refrigerator device type is on a different endpoint.
local refrigerator_device_type_ep = 59
local refrigerator_ep = 60

local mock_device = test.mock_device.build_test_matter_device({
  profile = t_utils.get_profile_definition("refrigerator-freezer-tn.yml"),
  manufacturer_info = {
    vendor_id = 0x0000,
    product_id = 0x0000,
  },
  endpoints = {
    {
      endpoint_id = 0,
      clusters = {
        { cluster_id = clusters.Basic.ID, cluster_type = "SERVER" },
      },
      device_types = {
        { device_type_id = 0x0016, device_type_revision = 1 }, -- RootNode
      }
    },
    {
      endpoint_id = refrigerator_device_type_ep,
      clusters = {},
      device_types = {
        { device_type_id = 0x0070, device_type_revision = 1 } -- Refrigerator
      }
    },
    {
      endpoint_id = refrigerator_ep,
      clusters = {
        { cluster_id = clusters.RefrigeratorAlarm.ID,  cluster_type = "SERVER" },
        { cluster_id = clusters.RefrigeratorAndTemperatureControlledCabinetMode.ID,  cluster_type = "SERVER" },
        { cluster_id = clusters.TemperatureControl.ID, cluster_type = "SERVER", feature_map = 3},
        { cluster_id = clusters.TemperatureMeasurement.ID, cluster_type = "SERVER", feature_map = 3},
      },
      device_types = {
        { device_type_id = 0x0071, device_type_revision = 1 } -- Temperature Controlled Cabinet
      }
    }
  }
})

local function test_init()
  test.disable_startup_messages()
  test.mock_device.add_test_device(mock_device)
  local cluster_subscribe_list = {
    clusters.RefrigeratorAlarm.attributes.State,
    clusters.RefrigeratorAndTemperatureControlledCabinetMode.attributes.CurrentMode,
    clusters.RefrigeratorAndTemperatureControlledCabinetMode.attributes.SupportedModes,
    clusters.TemperatureControl.attributes.TemperatureSetpoint,
    clusters.TemperatureControl.attributes.MaxTemperature,
    clusters.TemperatureControl.attributes.MinTemperature,
    clusters.TemperatureMeasurement.attributes.MeasuredValue
  }
  local subscribe_request = cluster_subscribe_list[1]:subscribe(mock_device)
  for i, cluster in ipairs(cluster_subscribe_list) do
    if i > 1 then
      subscribe_request:merge(cluster:subscribe(mock_device))
    end
  end
  test.socket.matter:__expect_send({ mock_device.id, subscribe_request })
  test.socket.device_lifecycle:__queue_receive({ mock_device.id, "added" })
  test.socket.device_lifecycle:__queue_receive({ mock_device.id, "init" })
  test.socket.matter:__expect_send({ mock_device.id, subscribe_request })
  test.socket.device_lifecycle:__queue_receive({ mock_device.id, "doConfigure"})
  local read_req = clusters.TemperatureControl.attributes.MinTemperature:read()
  read_req:merge(clusters.TemperatureControl.attributes.MaxTemperature:read())
  test.socket.matter:__expect_send({mock_device.id, read_req})
  mock_device:expect_metadata_update({ profile = "refrigerator-freezer-tn-tl" })
  mock_device:expect_metadata_update({ provisioning_state = "PROVISIONED" })
end
test.set_test_init_function(test_init)

test.register_message_test(
  "Single cabinet refrigerator: supported modes are reported on main and the mode command is sent to the refrigerator endpoint",
  {
    {
      channel = "matter",
      direction = "receive",
      message = {
        mock_device.id,
        clusters.RefrigeratorAndTemperatureControlledCabinetMode.attributes.SupportedModes:build_test_report_data(mock_device, refrigerator_ep,
          {
            clusters.RefrigeratorAndTemperatureControlledCabinetMode.types.ModeOptionStruct({ ["label"] = "Normal", ["mode"] = 0, ["mode_tags"] = {} }),
            clusters.RefrigeratorAndTemperatureControlledCabinetMode.types.ModeOptionStruct({ ["label"] = "Energy Save", ["mode"] = 1, ["mode_tags"] = {} })
          }
        )
      }
    },
    {
      channel = "capability",
      direction = "send",
      message = mock_device:generate_test_message("main", capabilities.mode.supportedModes({"Normal", "Energy Save"}, {visibility = {displayed = false}}))
    },
    {
      channel = "capability",
      direction = "send",
      message = mock_device:generate_test_message("main", capabilities.mode.supportedArguments({"Normal", "Energy Save"}, {visibility = {displayed = false}}))
    },
    {
      channel = "capability",
      direction = "receive",
      message = {
        mock_device.id,
        { capability = "mode", component = "main", command = "setMode", args = {"Energy Save"}}
      }
    },
    {
      channel = "matter",
      direction = "send",
      message = {
        mock_device.id,
        clusters.RefrigeratorAndTemperatureControlledCabinetMode.server.commands.ChangeToMode(mock_device, refrigerator_ep, 1)
      }
    }
  },
  {
     min_api_version = 15
  }
)

test.run_registered_tests()
