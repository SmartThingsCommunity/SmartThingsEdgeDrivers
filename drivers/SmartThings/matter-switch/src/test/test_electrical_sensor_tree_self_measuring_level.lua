-- Copyright © 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

local test = require "integration_test"
local clusters = require "st.matter.clusters"
local t_utils = require "integration_test.utils"
local version = require "version"

if version.api < 11 then
  clusters.ElectricalEnergyMeasurement = require "embedded_clusters.ElectricalEnergyMeasurement"
  clusters.ElectricalPowerMeasurement = require "embedded_clusters.ElectricalPowerMeasurement"
  clusters.PowerTopology = require "embedded_clusters.PowerTopology"
end

if version.api < 16 then
  clusters.Descriptor = require "embedded_clusters.Descriptor"
end

-- Catch nil elements errors gracefully without receiving a coroutine error
if version.api < 21 then
  clusters.ElectricalEnergyMeasurement.types.EnergyMeasurementStruct = require "embedded_clusters.ElectricalEnergyMeasurement.types.EnergyMeasurementStruct"
end

-- Each output endpoint is a Mounted Dimmable Load Control that is also a Dimmable Plug-in Unit and an Electrical Sensor.
-- The Electrical Sensor uses the TREE topology to measure its own endpoint, so its PartsList is empty.
local function self_measuring_output_ep(endpoint_id)
  return {
    endpoint_id = endpoint_id,
    clusters = {
      { cluster_id = clusters.OnOff.ID, cluster_type = "SERVER", cluster_revision = 1, feature_map = 0 },
      { cluster_id = clusters.LevelControl.ID, cluster_type = "SERVER", feature_map = 2 }, -- LT
      { cluster_id = clusters.ElectricalPowerMeasurement.ID, cluster_type = "SERVER", feature_map = 0 },
      { cluster_id = clusters.ElectricalEnergyMeasurement.ID, cluster_type = "SERVER", feature_map = 9 }, -- IMPE | PERE
      { cluster_id = clusters.PowerTopology.ID, cluster_type = "SERVER", feature_map = 2 }, -- TREE_TOPOLOGY
    },
    device_types = {
      -- the Plug-in Unit is listed first (for backwards compatibility), but the Mounted Dimmable Load Control must be preferred
      { device_type_id = 0x010B, device_type_revision = 1 }, -- Dimmable Plug-in Unit
      { device_type_id = 0x0110, device_type_revision = 1 }, -- Mounted Dimmable Load Control
      { device_type_id = 0x0510, device_type_revision = 1 }, -- Electrical Sensor
    }
  }
end

local mock_device = test.mock_device.build_test_matter_device({
  profile = t_utils.get_profile_definition("switch-binary.yml"),
  manufacturer_info = { vendor_id = 0x0000, product_id = 0x0000 },
  endpoints = {
    {
      endpoint_id = 0,
      clusters = { { cluster_id = clusters.Basic.ID, cluster_type = "SERVER" } },
      device_types = { { device_type_id = 0x0016, device_type_revision = 1 } } -- RootNode
    },
    self_measuring_output_ep(1),
    self_measuring_output_ep(2),
  },
})

local subscribed_attributes = {
  clusters.OnOff.attributes.OnOff,
  clusters.Descriptor.attributes.PartsList,
}

local function test_init()
  test.mock_device.add_test_device(mock_device)
  local subscribe_request = subscribed_attributes[1]:subscribe(mock_device)
  for i, cluster in ipairs(subscribed_attributes) do
    if i > 1 then
      subscribe_request:merge(cluster:subscribe(mock_device))
    end
  end
  test.socket.matter:__expect_send({ mock_device.id, subscribe_request })
end
test.set_test_init_function(test_init)

test.register_coroutine_test(
  "Self-measuring TREE Electrical Sensors with an empty PartsList should add power and energy to a Mounted Dimmable Load Control profile",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_device.id, "doConfigure" })
    test.socket.matter:__expect_send({mock_device.id, clusters.LevelControl.attributes.Options:write(mock_device, 1, clusters.LevelControl.types.OptionsBitmap.EXECUTE_IF_OFF)})
    test.socket.matter:__expect_send({mock_device.id, clusters.LevelControl.attributes.Options:write(mock_device, 2, clusters.LevelControl.types.OptionsBitmap.EXECUTE_IF_OFF)})
    mock_device:expect_metadata_update({ provisioning_state = "PROVISIONED" })
    test.wait_for_events()
    test.socket.matter:__queue_receive({ mock_device.id, clusters.Descriptor.attributes.PartsList:build_test_report_data(mock_device, 1, {})})
    test.socket.matter:__queue_receive({ mock_device.id, clusters.Descriptor.attributes.PartsList:build_test_report_data(mock_device, 2, {})})
    mock_device:expect_metadata_update({ profile = "switch-level-power-energy-powerConsumption" })
    mock_device:expect_device_create({
      type = "EDGE_CHILD",
      label = "nil 2",
      profile = "switch-level-power-energy-powerConsumption",
      parent_device_id = mock_device.id,
      parent_assigned_child_key = string.format("%d", 2)
    })
  end,
  {
    test_init = test_init,
    min_api_version = 14
  }
)

test.run_registered_tests()
