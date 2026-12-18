-- Copyright 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

local test = require "integration_test"
local capabilities = require "st.capabilities"
local clusters = require "st.zigbee.zcl.clusters"
local zigbee_test_utils = require "integration_test.zigbee_test_utils"
local t_utils = require "integration_test.utils"
local zigbee_constants = require "st.zigbee.constants"

local ElectricalMeasurement = clusters.ElectricalMeasurement
local SimpleMetering = clusters.SimpleMetering

local mock_device = test.mock_device.build_test_zigbee_device(
  {
    profile = t_utils.get_profile_definition("switch-power-energy.yml"),
    zigbee_endpoints = {
      [1] = {
        id = 1,
        manufacturer = "Third Reality, Inc",
        model = "3RSP02064Z",
        server_clusters = { 0x0006, 0x0702, 0x0B04 }
      }
    }
  }
)

zigbee_test_utils.prepare_zigbee_env_info()

local function test_init()
  test.disable_startup_messages()
  test.mock_device.add_test_device(mock_device)
end

test.set_test_init_function(test_init)

test.register_coroutine_test(
  "Power and energy reports are scaled when the plug has not reported its divisors",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_device.id, "init" })
    test.wait_for_events()

    test.socket.zigbee:__queue_receive({
      mock_device.id,
      ElectricalMeasurement.attributes.ActivePower:build_test_attr_report(mock_device, 1066)
    })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.powerMeter.power({ value = 106.6, unit = "W" }))
    )
    test.socket.devices:__expect_send({
      "register_native_capability_attr_handler",
      { device_uuid = mock_device.id, capability_id = "powerMeter", capability_attr_id = "power" }
    })
    test.wait_for_events()

    test.socket.zigbee:__queue_receive({
      mock_device.id,
      SimpleMetering.attributes.CurrentSummationDelivered:build_test_attr_report(mock_device, 49)
    })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.energyMeter.energy({ value = 0.049, unit = "kWh" }))
    )
  end,
  {
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "Device init should preserve divisors the plug has already reported",
  function()
    mock_device:set_field(zigbee_constants.SIMPLE_METERING_DIVISOR_KEY, 100, {persist = true})
    mock_device:set_field(zigbee_constants.ELECTRICAL_MEASUREMENT_DIVISOR_KEY, 1, {persist = true})
    test.socket.device_lifecycle:__queue_receive({ mock_device.id, "init" })
    test.wait_for_events()
    assert(mock_device:get_field(zigbee_constants.SIMPLE_METERING_DIVISOR_KEY) == 100)
    assert(mock_device:get_field(zigbee_constants.ELECTRICAL_MEASUREMENT_DIVISOR_KEY) == 1)
  end,
  {
    min_api_version = 14
  }
)

test.run_registered_tests()
