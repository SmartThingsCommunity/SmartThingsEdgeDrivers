-- Copyright 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

local test = require "integration_test"
local capabilities = require "st.capabilities"
local clusters = require "st.zigbee.zcl.clusters"
local zigbee_test_utils = require "integration_test.zigbee_test_utils"
local t_utils = require "integration_test.utils"

local Thermostat = clusters.Thermostat
local FanControl = clusters.FanControl
local RelativeHumidity = clusters.RelativeHumidity
local SystemMode = Thermostat.attributes.SystemMode
local FanMode = FanControl.attributes.FanMode
local HEAT_SP = Thermostat.attributes.OccupiedHeatingSetpoint
local COOL_SP = Thermostat.attributes.OccupiedCoolingSetpoint

-- Same lua_libs harness workaround as the Z-Wave ST25Z tests: without
-- ST_CAPABILITY_JSON_DIR, mock_capability_channel rebuilds capability JSON
-- from `.arguments` (never set; aware.lua only sets `.arg_list`), so every
-- setter command fails with "Too many args". Seed the cache from the bundled
-- JSON so that path is never reached. Only the setters this subdriver still
-- owns need seeding; thermostatMode/thermostatFanMode commands now fall
-- through to the base driver's generic handlers and are covered there.
do
  local mock_capability_channel = require "integration_test.mock_capability_channel"
  local st_json = require "st.json"

  local function seed_capability_json(capability_id)
    local raw_json = require("st.capabilities.generated." .. capability_id)
    local cap = capabilities.build_cap_from_json_string(raw_json, false)

    local inlined = {
      id = cap.ID, name = cap.NAME, version = cap.version, attributes = {}, commands = {}
    }
    for key, value in pairs(cap) do
      if key ~= "commands" and type(value) == "table" and value.schema ~= nil then
        inlined.attributes[key] = { schema = value.schema }
        if value.enumCommands then
          inlined.attributes[key].enumCommands = value.enumCommands
        end
      end
    end
    for cmd_name, cmd in pairs(cap.commands) do
      inlined.commands[cmd_name] = { name = cmd.NAME, arguments = cmd.arg_list or {} }
    end

    mock_capability_channel:__load_capability_definition(capability_id, 1, st_json.encode(inlined))
  end

  seed_capability_json("thermostatHeatingSetpoint")
  seed_capability_json("thermostatCoolingSetpoint")
end

local mock_device = test.mock_device.build_test_zigbee_device({
  profile = t_utils.get_profile_definition("thermostat-sensi-st25z.yml"),
  zigbee_endpoints = {
    [1] = {
      id = 1,
      manufacturer = "Copeland",
      model = "1F76U-22Z2W",
      server_clusters = { 0x0000, 0x0003, 0x0201, 0x0202, 0x0204, 0x0405 }
    }
  }
})

zigbee_test_utils.prepare_zigbee_env_info()
local function test_init()
  test.mock_device.add_test_device(mock_device)
end
test.set_test_init_function(test_init)

local REFRESH_ATTRIBUTES = {
  Thermostat.attributes.LocalTemperature,
  HEAT_SP,
  COOL_SP,
  SystemMode,
  Thermostat.attributes.ThermostatRunningState,
  Thermostat.attributes.HVACSystemTypeConfiguration,
  Thermostat.attributes.MinHeatSetpointLimit,
  Thermostat.attributes.MaxHeatSetpointLimit,
  Thermostat.attributes.MinCoolSetpointLimit,
  Thermostat.attributes.MaxCoolSetpointLimit,
  FanMode,
  RelativeHumidity.attributes.MeasuredValue,
}

local function expect_reads(attributes)
  for _, attribute in ipairs(attributes) do
    test.socket.zigbee:__expect_send({ mock_device.id, attribute:read(mock_device) })
  end
end

-- The driver staggers every burst of sends (refresh, doConfigure) SEND_GAP_S
-- apart via device.thread:call_with_delay, to leave the hub's radio room to
-- ack the device's previous response before firing the next request. Arm
-- one pre-queued oneshot timer per message before triggering the event,
-- then advance past the whole burst to flush them in order.
local SEND_GAP_S = 0.2

local function arm_staggered_timers(count)
  for i=1,count do
    test.timer.__create_and_queue_test_time_advance_timer((i - 1) * SEND_GAP_S, "oneshot")
  end
end

local function advance_staggered(count)
  test.mock_time.advance_time((count - 1) * SEND_GAP_S)
end

local function expect_write(attribute, value)
  test.socket.zigbee:__expect_send({ mock_device.id, attribute:write(mock_device, value) })
end

local function queue_report(attribute, value)
  test.socket.zigbee:__queue_receive({
    mock_device.id, attribute:build_test_attr_report(mock_device, value)
  })
end

local function expect_event(event)
  test.socket.capability:__expect_send(mock_device:generate_test_message("main", event))
end

-- Seed the current state of a setpoint the deadband logic reads back.
local function seed_state(event)
  expect_event(event)
  mock_device:emit_event(event)
  test.wait_for_events()
end

local function send_command(capability, command, args)
  test.socket.capability:__queue_receive({
    mock_device.id, { capability = capability, component = "main", command = command, args = args }
  })
end

local function heat_f(v)
  return capabilities.thermostatHeatingSetpoint.heatingSetpoint({ value = v, unit = "F" })
end

local function cool_f(v)
  return capabilities.thermostatCoolingSetpoint.coolingSetpoint({ value = v, unit = "F" })
end

local BASE_MODES = { "off", "heat", "cool", "auto" }

----------------------------------------------------------------------
-- Lifecycle
----------------------------------------------------------------------

test.register_coroutine_test(
  "Added should seed idle state and supported modes, then read every attribute",
  function()
    test.socket.zigbee:__set_channel_ordering("relaxed")
    arm_staggered_timers(#REFRESH_ATTRIBUTES)
    test.socket.device_lifecycle:__queue_receive({ mock_device.id, "added" })
    expect_event(capabilities.thermostatOperatingState.thermostatOperatingState.idle())
    expect_event(capabilities.thermostatFanMode.supportedThermostatFanModes({ "auto", "on" },
      { visibility = { displayed = false } }))
    expect_event(capabilities.thermostatMode.supportedThermostatModes(BASE_MODES,
      { visibility = { displayed = false } }))
    expect_reads(REFRESH_ATTRIBUTES)
    advance_staggered(#REFRESH_ATTRIBUTES)
  end
)

test.register_coroutine_test(
  "doConfigure should bind clusters and configure attribute reporting",
  function()
    test.socket.zigbee:__set_channel_ordering("relaxed")
    local reporting = {
      { Thermostat.attributes.LocalTemperature, 30, 300, 25 },
      { HEAT_SP, 1, 600, 10 },
      { COOL_SP, 1, 600, 10 },
      { SystemMode, 1, 600, 1 },
      { Thermostat.attributes.ThermostatRunningState, 1, 600, 1 },
      { Thermostat.attributes.HVACSystemTypeConfiguration, 1, 600, 1 },
      { FanMode, 1, 600, 1 },
      { RelativeHumidity.attributes.MeasuredValue, 60, 600, 100 },
    }
    local message_count = 3 + #reporting -- 3 binds + configure_reporting per attribute
    arm_staggered_timers(message_count)
    test.socket.device_lifecycle:__queue_receive({ mock_device.id, "doConfigure" })
    for _, cluster in ipairs({ Thermostat, FanControl, RelativeHumidity }) do
      test.socket.zigbee:__expect_send({ mock_device.id,
        zigbee_test_utils.build_bind_request(
          mock_device, zigbee_test_utils.mock_hub_eui, cluster.ID) })
    end
    for _, r in ipairs(reporting) do
      test.socket.zigbee:__expect_send({ mock_device.id,
        r[1]:configure_reporting(mock_device, r[2], r[3], r[4]) })
    end
    advance_staggered(message_count)
    mock_device:expect_metadata_update({ provisioning_state = "PROVISIONED" })
  end
)

test.register_coroutine_test(
  "Refresh should read every attribute",
  function()
    test.socket.zigbee:__set_channel_ordering("relaxed")
    arm_staggered_timers(#REFRESH_ATTRIBUTES)
    send_command("refresh", "refresh", {})
    expect_reads(REFRESH_ATTRIBUTES)
    advance_staggered(#REFRESH_ATTRIBUTES)
  end
)

----------------------------------------------------------------------
-- Attribute reports
--
-- SystemMode, ThermostatRunningState and FanMode reports, and
-- thermostatMode/thermostatFanMode commands, are no longer tested here:
-- they fall through to the base zigbee-thermostat driver's own generic
-- handlers (identical mapping for this device's wire values) and are
-- covered by that driver's test suite. Same for RelativeHumidity, which
-- falls through to st.zigbee.defaults.
----------------------------------------------------------------------

test.register_coroutine_test(
  "Local temperature should be emitted in degF to 0.1 degree",
  function()
    queue_report(Thermostat.attributes.LocalTemperature, 2111) -- 21.11 degC
    expect_event(capabilities.temperatureMeasurement.temperature({ value = 70.0, unit = "F" }))
    test.wait_for_events()
    queue_report(Thermostat.attributes.LocalTemperature, 2250) -- 22.5 degC
    expect_event(capabilities.temperatureMeasurement.temperature({ value = 72.5, unit = "F" }))
  end
)

test.register_coroutine_test(
  "Invalid local temperature (0x8000) should be ignored",
  function()
    queue_report(Thermostat.attributes.LocalTemperature, -0x8000)
  end
)

test.register_coroutine_test(
  "Setpoint reports should be emitted as whole degF",
  function()
    queue_report(HEAT_SP, 2000) -- 20.00 degC = 68 degF
    expect_event(heat_f(68))
    test.wait_for_events()
    queue_report(COOL_SP, 2556) -- 25.56 degC = 78.0 degF
    expect_event(cool_f(78))
  end
)

test.register_coroutine_test(
  "Heat pump HVAC configuration should add emergency heat to supported modes",
  function()
    -- heat pump, 2 heat stages
    queue_report(Thermostat.attributes.HVACSystemTypeConfiguration, 0x14)
    expect_event(capabilities.thermostatMode.supportedThermostatModes(
      { "off", "heat", "cool", "auto", "emergency heat" }, { visibility = { displayed = false } }))
    test.wait_for_events()
    queue_report(Thermostat.attributes.HVACSystemTypeConfiguration, 0x10) -- heat pump, 1 heat stage
    expect_event(capabilities.thermostatMode.supportedThermostatModes(
      { "off", "heat", "cool", "auto", "emergency heat" }, { visibility = { displayed = false } }))
  end
)

test.register_coroutine_test(
  "Conventional HVAC configuration should not offer emergency heat",
  function()
    queue_report(Thermostat.attributes.HVACSystemTypeConfiguration, 0x05) -- 2 heat / 2 cool stages
    expect_event(capabilities.thermostatMode.supportedThermostatModes(BASE_MODES,
      { visibility = { displayed = false } }))
  end
)

test.register_coroutine_test(
  "Setpoint limit reports should emit setpoint ranges once min and max are known",
  function()
    queue_report(Thermostat.attributes.MinHeatSetpointLimit, 722) -- 45 degF
    test.wait_for_events()
    queue_report(Thermostat.attributes.MaxHeatSetpointLimit, 3222) -- 90 degF
    expect_event(capabilities.thermostatHeatingSetpoint.heatingSetpointRange(
      { value = { minimum = 45, maximum = 90 }, unit = "F" }))
    test.wait_for_events()
    queue_report(Thermostat.attributes.MinCoolSetpointLimit, 833) -- 47 degF
    test.wait_for_events()
    queue_report(Thermostat.attributes.MaxCoolSetpointLimit, 3722) -- 99 degF
    expect_event(capabilities.thermostatCoolingSetpoint.coolingSetpointRange(
      { value = { minimum = 47, maximum = 99 }, unit = "F" }))
  end
)

----------------------------------------------------------------------
-- Setpoint commands
----------------------------------------------------------------------

test.register_coroutine_test(
  "Heating setpoint in degF with no deadband conflict should write heat only",
  function()
    test.timer.__create_and_queue_test_time_advance_timer(1, "oneshot")
    send_command("thermostatHeatingSetpoint", "setHeatingSetpoint", { 70 })
    expect_write(HEAT_SP, 2111)
    test.wait_for_events()
    test.mock_time.advance_time(1)
    expect_reads({ HEAT_SP })
  end
)

test.register_coroutine_test(
  "Heating setpoint in degC should be rounded to whole degF before writing",
  function()
    test.timer.__create_and_queue_test_time_advance_timer(1, "oneshot")
    send_command("thermostatHeatingSetpoint", "setHeatingSetpoint", { 21 }) -- 69.8 degF -> 70
    expect_write(HEAT_SP, 2111)
    test.wait_for_events()
    test.mock_time.advance_time(1)
    expect_reads({ HEAT_SP })
  end
)

test.register_coroutine_test(
  "Heating setpoint above the default limit should be clamped to 97 degF",
  function()
    test.timer.__create_and_queue_test_time_advance_timer(1, "oneshot")
    send_command("thermostatHeatingSetpoint", "setHeatingSetpoint", { 99 })
    expect_write(HEAT_SP, 3611)
    test.wait_for_events()
    test.mock_time.advance_time(1)
    expect_reads({ HEAT_SP })
  end
)

test.register_coroutine_test(
  "Cooling setpoint below the default limit should be clamped to 47 degF",
  function()
    test.timer.__create_and_queue_test_time_advance_timer(1, "oneshot")
    send_command("thermostatCoolingSetpoint", "setCoolingSetpoint", { 41 })
    expect_write(COOL_SP, 833)
    test.wait_for_events()
    test.mock_time.advance_time(1)
    expect_reads({ COOL_SP })
  end
)

test.register_coroutine_test(
  "Device-reported max heat limit should take precedence over the default",
  function()
    queue_report(Thermostat.attributes.MaxHeatSetpointLimit, 3222) -- 90 degF
    test.wait_for_events()
    test.timer.__create_and_queue_test_time_advance_timer(1, "oneshot")
    send_command("thermostatHeatingSetpoint", "setHeatingSetpoint", { 95 })
    expect_write(HEAT_SP, 3222)
    test.wait_for_events()
    test.mock_time.advance_time(1)
    expect_reads({ HEAT_SP })
  end
)

test.register_coroutine_test(
  "Heating setpoint inside the deadband should push cooling up first",
  function()
    seed_state(cool_f(72))
    test.timer.__create_and_queue_test_time_advance_timer(1, "oneshot")
    send_command("thermostatHeatingSetpoint", "setHeatingSetpoint", { 72 })
    expect_write(COOL_SP, 2333) -- 74 degF
    expect_write(HEAT_SP, 2222) -- 72 degF
    test.wait_for_events()
    test.mock_time.advance_time(1)
    expect_reads({ COOL_SP, HEAT_SP })
  end
)

test.register_coroutine_test(
  "Heating setpoint exactly at the deadband edge should not touch cooling",
  function()
    seed_state(cool_f(74))
    test.timer.__create_and_queue_test_time_advance_timer(1, "oneshot")
    send_command("thermostatHeatingSetpoint", "setHeatingSetpoint", { 72 })
    expect_write(HEAT_SP, 2222)
    test.wait_for_events()
    test.mock_time.advance_time(1)
    expect_reads({ HEAT_SP })
  end
)

test.register_coroutine_test(
  "Cooling setpoint inside the deadband should push heating down first",
  function()
    seed_state(heat_f(70))
    test.timer.__create_and_queue_test_time_advance_timer(1, "oneshot")
    send_command("thermostatCoolingSetpoint", "setCoolingSetpoint", { 69 })
    expect_write(HEAT_SP, 1944) -- 67 degF
    expect_write(COOL_SP, 2056) -- 69 degF
    test.wait_for_events()
    test.mock_time.advance_time(1)
    expect_reads({ HEAT_SP, COOL_SP })
  end
)

test.register_coroutine_test(
  "Heating setpoint that would push cooling past its limit should clamp both to the deadband",
  function()
    queue_report(Thermostat.attributes.MaxCoolSetpointLimit, 2667) -- 80 degF
    test.wait_for_events()
    seed_state(cool_f(79))
    test.timer.__create_and_queue_test_time_advance_timer(1, "oneshot")
    send_command("thermostatHeatingSetpoint", "setHeatingSetpoint", { 79 })
    -- cool's max (80) limits heat to at most 78 (80 - DEADBAND_F) to keep the
    -- deadband, so the requested 79 is itself clamped down to 78 first.
    expect_write(COOL_SP, 2667) -- 80 degF (cool's own max)
    expect_write(HEAT_SP, 2556) -- 78 degF, not the requested 79
    test.wait_for_events()
    test.mock_time.advance_time(1)
    expect_reads({ COOL_SP, HEAT_SP })
  end
)

test.register_coroutine_test(
  "Cooling setpoint that would push heating past its limit should clamp both to the deadband",
  function()
    queue_report(Thermostat.attributes.MinHeatSetpointLimit, 1000) -- 50 degF
    test.wait_for_events()
    seed_state(heat_f(52))
    test.timer.__create_and_queue_test_time_advance_timer(1, "oneshot")
    send_command("thermostatCoolingSetpoint", "setCoolingSetpoint", { 51 })
    -- heat's min (50) limits cool to at least 52 (50 + DEADBAND_F) to keep
    -- the deadband, so the requested 51 is itself clamped up to 52 first.
    expect_write(HEAT_SP, 1000) -- 50 degF (heat's own min)
    expect_write(COOL_SP, 1111) -- 52 degF, not the requested 51
    test.wait_for_events()
    test.mock_time.advance_time(1)
    expect_reads({ HEAT_SP, COOL_SP })
  end
)

test.run_registered_tests()
