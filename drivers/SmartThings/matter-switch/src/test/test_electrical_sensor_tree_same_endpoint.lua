-- Copyright © 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

-- A TREE-topology Electrical Sensor on the same endpoint as the OnOff server it measures, with an empty
-- PartsList (Matter Core 11.8.4: a TREE endpoint "provides or consumes power to/from itself and its child
-- endpoints"). The OnOff endpoint must be profiled with power and energy.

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

local mock_device = test.mock_device.build_test_matter_device({
  profile = t_utils.get_profile_definition("plug-binary.yml"),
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
        { device_type_id = 0x0016, device_type_revision = 1 } -- RootNode
      }
    },
    {
      endpoint_id = 1,
      clusters = {
        { cluster_id = clusters.OnOff.ID, cluster_type = "SERVER", cluster_revision = 1, feature_map = 0, },
        { cluster_id = clusters.ElectricalEnergyMeasurement.ID, cluster_type = "SERVER", feature_map = 14, },
        { cluster_id = clusters.ElectricalPowerMeasurement.ID, cluster_type = "SERVER", feature_map = 0, },
        { cluster_id = clusters.PowerTopology.ID, cluster_type = "SERVER", feature_map = 2, }, -- TREE_TOPOLOGY
      },
      device_types = {
        { device_type_id = 0x010A, device_type_revision = 1 }, -- On/Off Plug-in Unit
        { device_type_id = 0x0510, device_type_revision = 1 }, -- Electrical Sensor
      }
    },
  },
})

-- the initial profile (plug-binary) has no power or energy capabilities
local subscribed_attributes = {
  clusters.OnOff.attributes.OnOff,
  clusters.Descriptor.attributes.PartsList,
}

local function test_init()
  test.mock_device.add_test_device(mock_device)
  local subscribe_request = subscribed_attributes[1]:subscribe(mock_device)
  for i, attribute in ipairs(subscribed_attributes) do
    if i > 1 then
      subscribe_request:merge(attribute:subscribe(mock_device))
    end
  end
  test.socket.matter:__expect_send({ mock_device.id, subscribe_request })
end
test.set_test_init_function(test_init)

test.register_coroutine_test(
  "TREE Electrical Sensor on the OnOff endpoint with an empty PartsList profiles that endpoint with power and energy",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_device.id, "doConfigure" })
    mock_device:expect_metadata_update({ provisioning_state = "PROVISIONED" })
    test.wait_for_events()
    test.socket.matter:__queue_receive({ mock_device.id, clusters.Descriptor.attributes.PartsList:build_test_report_data(mock_device, 1, {}) })
    mock_device:expect_metadata_update({ profile = "plug-power-energy-powerConsumption" })
  end,
  {
    min_api_version = 14
  }
)

-- An Electrical Sensor endpoint without OnOff and with an empty PartsList measures nothing the driver can map,
-- so its OnOff endpoint keeps the plain profile (unchanged by the same-endpoint rule).
local mock_sensor_only = test.mock_device.build_test_matter_device({
  profile = t_utils.get_profile_definition("plug-binary.yml"),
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
        { device_type_id = 0x0016, device_type_revision = 1 } -- RootNode
      }
    },
    {
      endpoint_id = 1,
      clusters = {
        { cluster_id = clusters.ElectricalEnergyMeasurement.ID, cluster_type = "SERVER", feature_map = 14, },
        { cluster_id = clusters.ElectricalPowerMeasurement.ID, cluster_type = "SERVER", feature_map = 0, },
        { cluster_id = clusters.PowerTopology.ID, cluster_type = "SERVER", feature_map = 2, }, -- TREE_TOPOLOGY
      },
      device_types = {
        { device_type_id = 0x0510, device_type_revision = 1 }, -- Electrical Sensor
      }
    },
    {
      endpoint_id = 2,
      clusters = {
        { cluster_id = clusters.OnOff.ID, cluster_type = "SERVER", cluster_revision = 1, feature_map = 0, },
      },
      device_types = {
        { device_type_id = 0x010A, device_type_revision = 1 }, -- On/Off Plug-in Unit
      }
    },
  },
})

local function test_init_sensor_only()
  test.mock_device.add_test_device(mock_sensor_only)
  local subscribe_request = subscribed_attributes[1]:subscribe(mock_sensor_only)
  for i, attribute in ipairs(subscribed_attributes) do
    if i > 1 then
      subscribe_request:merge(attribute:subscribe(mock_sensor_only))
    end
  end
  test.socket.matter:__expect_send({ mock_sensor_only.id, subscribe_request })
end

test.register_coroutine_test(
  "TREE Electrical Sensor without OnOff and with an empty PartsList is not associated with any endpoint",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_sensor_only.id, "doConfigure" })
    mock_sensor_only:expect_metadata_update({ provisioning_state = "PROVISIONED" })
    test.wait_for_events()
    test.socket.matter:__queue_receive({ mock_sensor_only.id, clusters.Descriptor.attributes.PartsList:build_test_report_data(mock_sensor_only, 1, {}) })
    mock_sensor_only:expect_metadata_update({ profile = "plug-binary" })
  end,
  {
    test_init = test_init_sensor_only,
    min_api_version = 14
  }
)

test.run_registered_tests()
