local capabilities = require "st.capabilities"
local utils = require "st.utils"
local device_management = require "st.zigbee.device_management"
local clusters = require "st.zigbee.zcl.clusters"

local Thermostat = clusters.Thermostat
local FanControl = clusters.FanControl
local RelativeHumidity = clusters.RelativeHumidity

----------------------------------------------------------------------
-- Units and limits
----------------------------------------------------------------------

-- Zigbee carries every temperature as int16 hundredths of a degree C. Like the
-- Z-Wave ST25Z driver, we emit in degF with whole-degree setpoints so the app
-- stays in integer steps; the Location's temperature scale handles C display.
-- (The base driver's own setpoint/temperature defaults emit degC, so this
-- device still needs its own report handlers for that alone.)
local INVALID_TEMPERATURE = -0x8000 -- 0x8000 read as int16

local HEAT_MIN_F, HEAT_MAX_F = 45.0, 97.0
local COOL_MIN_F, COOL_MAX_F = 47.0, 99.0
local DEADBAND_F = 2.0

-- Device-reported setpoint limits (degF), when the thermostat exposes them.
-- These take precedence over the hardcoded defaults above.
local LIMIT_FIELDS = {
  min_heat = "sensi_min_heat_f",
  max_heat = "sensi_max_heat_f",
  min_cool = "sensi_min_cool_f",
  max_cool = "sensi_max_cool_f",
}

local function zb_to_f(raw)
  return utils.c_to_f(raw / 100.0)
end

local function f_to_zb(f)
  return utils.round(utils.f_to_c(f) * 100)
end

local function round_tenth(x)
  return utils.round(x * 10) / 10
end

-- Capability commands arrive unitless; anything under 40 is taken as degC
-- (same heuristic as the Z-Wave driver and upstream zigbee-thermostat).
local function command_to_f(value)
  if value == nil or value ~= value or value == math.huge or value == -math.huge then
    return nil
  end
  return (value < 40) and utils.c_to_f(value) or value
end

local function latest_setpoint_f(device, capability, attribute_name)
  local raw = device:get_latest_state("main", capability.ID, attribute_name)
  if raw == nil then return nil end
  return (raw < 40) and utils.c_to_f(raw) or raw
end

-- The device always enforces DEADBAND_F between heat and cool, but its own
-- Min/Max Heat/CoolSetpointLimit reports don't account for that - it reports
-- the same 45-99F range for both, which would require 0F separation at
-- either end. Clamp whichever bound would leave no room for the other side
-- to keep the deadband, so advertised/allowed values are always reachable.
local function setpoint_limits(device)
  local heat_min = device:get_field(LIMIT_FIELDS.min_heat) or HEAT_MIN_F
  local heat_max = device:get_field(LIMIT_FIELDS.max_heat) or HEAT_MAX_F
  local cool_min = device:get_field(LIMIT_FIELDS.min_cool) or COOL_MIN_F
  local cool_max = device:get_field(LIMIT_FIELDS.max_cool) or COOL_MAX_F
  return {
    heat_min = heat_min,
    heat_max = math.min(heat_max, cool_max - DEADBAND_F),
    cool_min = math.max(cool_min, heat_min + DEADBAND_F),
    cool_max = cool_max,
  }
end

----------------------------------------------------------------------
-- Reads
----------------------------------------------------------------------

-- The base driver's own doConfigure only binds Thermostat/FanControl/
-- PowerConfiguration and never configures attribute reporting intervals for
-- any of them; it also never binds RelativeHumidity at all. This device
-- needs its own tuned reporting config, so refresh/configure stay
-- device-specific even though most of the resulting reports are now
-- processed by the base driver's own handlers.
local REFRESH_ATTRIBUTES = {
  Thermostat.attributes.LocalTemperature,
  Thermostat.attributes.OccupiedHeatingSetpoint,
  Thermostat.attributes.OccupiedCoolingSetpoint,
  Thermostat.attributes.SystemMode,
  Thermostat.attributes.ThermostatRunningState,
  Thermostat.attributes.HVACSystemTypeConfiguration,
  Thermostat.attributes.MinHeatSetpointLimit,
  Thermostat.attributes.MaxHeatSetpointLimit,
  Thermostat.attributes.MinCoolSetpointLimit,
  Thermostat.attributes.MaxCoolSetpointLimit,
  FanControl.attributes.FanMode,
  RelativeHumidity.attributes.MeasuredValue,
}

-- Sending a burst of ZCL requests back-to-back leaves the hub's radio busy
-- transmitting the next one exactly when it should be APS-acking the
-- device's response to the previous one. If the device doesn't see that ack
-- in time it retransmits (duplicate Read/Configure Reporting/Bind responses,
-- same ZCL seqno, a few seconds apart - observed in the field on refresh and
-- doConfigure bursts). Spacing sends out reduces how often that happens; it
-- can't eliminate it, since the ack itself is handled by the radio stack
-- below this driver.
local SEND_GAP_S = 0.2

local function send_staggered(device, messages)
  for i, message in ipairs(messages) do
    device.thread:call_with_delay((i - 1) * SEND_GAP_S, function()
      device:send(message)
    end)
  end
end

local function do_refresh(driver, device)
  local messages = {}
  for _, attribute in ipairs(REFRESH_ATTRIBUTES) do
    table.insert(messages, attribute:read(device))
  end
  send_staggered(device, messages)
end

local function read_after(device, delay_s, attributes)
  device.thread:call_with_delay(delay_s, function()
    for _, attribute in ipairs(attributes) do
      device:send(attribute:read(device))
    end
  end)
end

----------------------------------------------------------------------
-- Attribute handlers
--
-- Only attributes this device needs handled differently from the base
-- zigbee-thermostat driver get a handler here. SystemMode, FanMode and
-- ThermostatRunningState reports, and thermostatMode/thermostatFanMode
-- commands, fall through to the base driver's own handlers, which do the
-- identical mapping for this device's wire values (plain ON/AUTO fan modes,
-- no heat-pump-specific operating states). RelativeHumidity falls through
-- to st.zigbee.defaults, which does the same 0xFFFF guard and rounding.
----------------------------------------------------------------------

local function local_temperature_handler(driver, device, value)
  if value.value == INVALID_TEMPERATURE then return end
  device:emit_event(capabilities.temperatureMeasurement.temperature({
    value = round_tenth(zb_to_f(value.value)), unit = "F"
  }))
end

local function heating_setpoint_handler(driver, device, value)
  device:emit_event(capabilities.thermostatHeatingSetpoint.heatingSetpoint({
    value = utils.round(zb_to_f(value.value)), unit = "F"
  }))
end

local function cooling_setpoint_handler(driver, device, value)
  device:emit_event(capabilities.thermostatCoolingSetpoint.coolingSetpoint({
    value = utils.round(zb_to_f(value.value)), unit = "F"
  }))
end

local function emit_setpoint_range(device, heat_or_cool)
  -- Gate on the raw device-reported fields (don't emit until both of this
  -- side's limits are actually known), but emit the deadband-clamped values.
  local raw_min = device:get_field(LIMIT_FIELDS["min_" .. heat_or_cool])
  local raw_max = device:get_field(LIMIT_FIELDS["max_" .. heat_or_cool])
  if raw_min == nil or raw_max == nil or raw_min >= raw_max then return end
  local limits = setpoint_limits(device)
  local min = limits[heat_or_cool .. "_min"]
  local max = limits[heat_or_cool .. "_max"]
  local event = (heat_or_cool == "heat")
    and capabilities.thermostatHeatingSetpoint.heatingSetpointRange
    or capabilities.thermostatCoolingSetpoint.coolingSetpointRange
  device:emit_event(event({ value = { minimum = min, maximum = max }, unit = "F" }))
end

local function setpoint_limit_handler_factory(min_or_max, heat_or_cool)
  local field = LIMIT_FIELDS[min_or_max .. "_" .. heat_or_cool]
  return function(driver, device, value)
    if value.value == INVALID_TEMPERATURE then return end
    device:set_field(field, utils.round(zb_to_f(value.value)))
    emit_setpoint_range(device, heat_or_cool)
  end
end

local BASE_MODES = {
  capabilities.thermostatMode.thermostatMode.off.NAME,
  capabilities.thermostatMode.thermostatMode.heat.NAME,
  capabilities.thermostatMode.thermostatMode.cool.NAME,
  capabilities.thermostatMode.thermostatMode.auto.NAME,
}

local function emit_supported_modes(device, with_emergency_heat)
  local modes = utils.deep_copy(BASE_MODES)
  if with_emergency_heat then
    table.insert(modes, capabilities.thermostatMode.thermostatMode.emergency_heat.NAME)
  end
  device:emit_event(capabilities.thermostatMode.supportedThermostatModes(modes,
    { visibility = { displayed = false } }))
end

-- HVACSystemTypeConfiguration: bits 0-1 cooling stages, bits 2-3 heating stages,
-- bit 4 heat pump. Emergency heat is offered on any heat-pump configuration.
-- The base driver derives supported modes from ControlSequenceOfOperation
-- instead, which this device doesn't report, so this stays device-specific.
local function hvac_system_type_handler(driver, device, value)
  emit_supported_modes(device, value:is_heating_system_type_set())
end

----------------------------------------------------------------------
-- Capability handlers
----------------------------------------------------------------------

local HeatSetpoint = Thermostat.attributes.OccupiedHeatingSetpoint
local CoolSetpoint = Thermostat.attributes.OccupiedCoolingSetpoint

local SETPOINT_SIDE = {
  heat = {
    attr = HeatSetpoint, other_attr = CoolSetpoint,
    capability = capabilities.thermostatHeatingSetpoint,
    attribute_name = capabilities.thermostatHeatingSetpoint.heatingSetpoint.NAME,
    other_capability = capabilities.thermostatCoolingSetpoint,
    other_attribute_name = capabilities.thermostatCoolingSetpoint.coolingSetpoint.NAME,
  },
  cool = {
    attr = CoolSetpoint, other_attr = HeatSetpoint,
    capability = capabilities.thermostatCoolingSetpoint,
    attribute_name = capabilities.thermostatCoolingSetpoint.coolingSetpoint.NAME,
    other_capability = capabilities.thermostatHeatingSetpoint,
    other_attribute_name = capabilities.thermostatHeatingSetpoint.heatingSetpoint.NAME,
  },
}

-- Setting one setpoint inside DEADBAND_F of the other pushes the other one
-- out first, so the thermostat never sees an invalid heat/cool pair. If
-- pushing it the full deadband would pass its own limit, it's clamped to
-- that limit instead of rejecting the request outright - e.g. asking for
-- the absolute max heat setpoint still succeeds, just with less than a full
-- deadband of separation from cool's own max. The base driver's own setpoint
-- setters have no deadband logic at all.
local function enforce_deadband_and_set(device, side, requested_f)
  local s = SETPOINT_SIDE[side]
  local limits = setpoint_limits(device)
  local min = limits[side .. "_min"]
  local max = limits[side .. "_max"]
  local value = utils.clamp_value(utils.round(requested_f), min, max)

  local other = latest_setpoint_f(device, s.other_capability, s.other_attribute_name)
  local needs_push
  if other == nil then
    needs_push = false
  elseif side == "heat" then
    needs_push = value > other - DEADBAND_F
  else
    needs_push = value < other + DEADBAND_F
  end

  if needs_push then
    local needed_other
    if side == "heat" then
      needed_other = math.min(value + DEADBAND_F, limits.cool_max)
    else
      needed_other = math.max(value - DEADBAND_F, limits.heat_min)
    end
    device:send(s.other_attr:write(device, f_to_zb(needed_other)))
    device:send(s.attr:write(device, f_to_zb(value)))
    read_after(device, 1, { s.other_attr, s.attr })
    return
  end

  device:send(s.attr:write(device, f_to_zb(value)))
  read_after(device, 1, { s.attr })
end

local function set_heating_setpoint(driver, device, command)
  local requested = command_to_f(command.args.setpoint)
  if requested == nil then return end
  enforce_deadband_and_set(device, "heat", requested)
end

local function set_cooling_setpoint(driver, device, command)
  local requested = command_to_f(command.args.setpoint)
  if requested == nil then return end
  enforce_deadband_and_set(device, "cool", requested)
end

----------------------------------------------------------------------
-- Lifecycle
----------------------------------------------------------------------

local function device_added(driver, device)
  -- Seed operating state so the provisioning UI doesn't hang waiting for it.
  device:emit_event(capabilities.thermostatOperatingState.thermostatOperatingState.idle())
  -- This device only ever offers Auto/On over Zigbee (no FanModeSequence
  -- report to derive it from, confirmed on a real device), so it's hardcoded
  -- rather than relying on the base driver's FanModeSequence-driven default.
  device:emit_event(capabilities.thermostatFanMode.supportedThermostatFanModes({
    capabilities.thermostatFanMode.thermostatFanMode.auto.NAME,
    capabilities.thermostatFanMode.thermostatFanMode.on.NAME,
  }, { visibility = { displayed = false } }))
  -- Replaced by the HVACSystemTypeConfiguration read once the device answers.
  emit_supported_modes(device, false)
  do_refresh(driver, device)
end

-- init fires on every hub reboot/driver update (added fires once, at
-- pairing). Binding and reporting survive a reboot, but a setpoint changed
-- locally while the hub was fully powered off is never resent on its own
-- once the radio comes back up, so without this the app would be left
-- showing a stale value until something else happens to refresh it.
-- Delayed to let the radio settle after the hub restarts, same as the
-- Z-Wave ST25Z driver's equivalent fix.
local INIT_REFRESH_DELAY_S = 10

local function device_init(driver, device)
  device.thread:call_with_delay(INIT_REFRESH_DELAY_S, function()
    do_refresh(driver, device)
  end)
end

-- min interval (s), max interval (s), reportable change
local REPORTING = {
  { Thermostat.attributes.LocalTemperature, 30, 300, 25 },  -- 0.25 degC
  { Thermostat.attributes.OccupiedHeatingSetpoint, 1, 600, 10 },
  { Thermostat.attributes.OccupiedCoolingSetpoint, 1, 600, 10 },
  { Thermostat.attributes.SystemMode, 1, 600, 1 },
  { Thermostat.attributes.ThermostatRunningState, 1, 600, 1 },
  { Thermostat.attributes.HVACSystemTypeConfiguration, 1, 600, 1 },
  { FanControl.attributes.FanMode, 1, 600, 1 },
  { RelativeHumidity.attributes.MeasuredValue, 60, 600, 100 }, -- 1 %RH
}

local function do_configure(driver, device)
  local hub_eui = driver.environment_info.hub_zigbee_eui
  local messages = {}
  for _, cluster in ipairs({ Thermostat, FanControl, RelativeHumidity }) do
    table.insert(messages, device_management.build_bind_request(device, cluster.ID, hub_eui))
  end
  for _, r in ipairs(REPORTING) do
    table.insert(messages, r[1]:configure_reporting(device, r[2], r[3], r[4]))
  end
  send_staggered(device, messages)
end

----------------------------------------------------------------------
-- Sub-driver table
----------------------------------------------------------------------

return {
  NAME = "thermostat-sensi-st25z",
  lifecycle_handlers = {
    added = device_added,
    init = device_init,
    doConfigure = do_configure,
  },
  capability_handlers = {
    [capabilities.thermostatHeatingSetpoint.ID] = {
      [capabilities.thermostatHeatingSetpoint.commands.setHeatingSetpoint.NAME] =
        set_heating_setpoint
    },
    [capabilities.thermostatCoolingSetpoint.ID] = {
      [capabilities.thermostatCoolingSetpoint.commands.setCoolingSetpoint.NAME] =
        set_cooling_setpoint
    },
    [capabilities.refresh.ID] = {
      [capabilities.refresh.commands.refresh.NAME] = do_refresh
    },
  },
  zigbee_handlers = {
    attr = {
      [Thermostat.ID] = {
        [Thermostat.attributes.LocalTemperature.ID] = local_temperature_handler,
        [Thermostat.attributes.OccupiedHeatingSetpoint.ID] = heating_setpoint_handler,
        [Thermostat.attributes.OccupiedCoolingSetpoint.ID] = cooling_setpoint_handler,
        [Thermostat.attributes.HVACSystemTypeConfiguration.ID] = hvac_system_type_handler,
        [Thermostat.attributes.MinHeatSetpointLimit.ID] =
          setpoint_limit_handler_factory("min", "heat"),
        [Thermostat.attributes.MaxHeatSetpointLimit.ID] =
          setpoint_limit_handler_factory("max", "heat"),
        [Thermostat.attributes.MinCoolSetpointLimit.ID] =
          setpoint_limit_handler_factory("min", "cool"),
        [Thermostat.attributes.MaxCoolSetpointLimit.ID] =
          setpoint_limit_handler_factory("max", "cool"),
      },
    }
  },
  can_handle = require("thermostat-sensi-st25z.can_handle"),
}
