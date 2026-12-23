-- Copyright 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

local capabilities = require "st.capabilities"
local zcl_clusters = require "st.zigbee.zcl.clusters"
local data_types = require "st.zigbee.data_types"
local battery_defaults = require "st.zigbee.defaults.battery_defaults"
local SinglePrecisionFloat = require "st.zigbee.data_types.SinglePrecisionFloat"
local zcl_global_commands = require "st.zigbee.zcl.global_commands"
local Status = require "st.zigbee.generated.types.ZclStatus"

local IASZone = zcl_clusters.IASZone
local CarbonMonoxideCluster = zcl_clusters.CarbonMonoxide
local TemperatureMeasurement = zcl_clusters.TemperatureMeasurement
local IASWD = zcl_clusters.IASWD
local SirenConfiguration = IASWD.types.SirenConfiguration
local carbonMonoxide = capabilities.carbonMonoxideDetector
local alarm = capabilities.alarm
local smokeDetector = capabilities.smokeDetector
local carbonMonoxideMeasurement = capabilities.carbonMonoxideMeasurement
local tamperAlert = capabilities.tamperAlert

local ALARM_COMMAND = "alarmCommand"
local SMOKE_CLEAR_TIMER = "smokeClearTimer"
local CARBON_MONOXIDE_CLEAR_TIMER = "carbonMonoxideClearTimer"
local DEFAULT_MAX_WARNING_DURATION = 0x00F0
local CarbonMonoxideEndpoint = 0x2E
local SmokeAlarmEndpoint = 0x23
local TEMPERATURE_ENDPOINT = 0x26

local alarm_command = {
  OFF = 0,
  SIREN = 1
}

local CONFIGURATIONS = {
  {
    cluster = CarbonMonoxideCluster.ID,
    attribute = CarbonMonoxideCluster.attributes.MeasuredValue.ID,
    minimum_interval = 30,
    maximum_interval = 600,
    data_type = data_types.SinglePrecisionFloat,
    reportable_change = SinglePrecisionFloat(0, -20, 0.048576)  -- 0, -20, 0.048576 is 1ppm in SinglePrecisionFloat
  }
}

local function get_current_max_warning_duration(device)
  return device.preferences.maxWarningDuration == nil and DEFAULT_MAX_WARNING_DURATION or device.preferences.maxWarningDuration
end

local function device_added(driver, device)
  device:emit_event(alarm.alarm.off())
  device:emit_event(smokeDetector.smoke.clear())
  device:emit_event(carbonMonoxide.carbonMonoxide.clear())
  device:emit_event(tamperAlert.tamper.clear())
  device:emit_event(carbonMonoxideMeasurement.carbonMonoxideLevel({value = 0, unit = "ppm"}))
end

local function device_init(driver, device)
  battery_defaults.build_linear_voltage_init(2.6, 3.1)(driver, device)
  if CONFIGURATIONS ~= nil then
    for _, attribute in ipairs(CONFIGURATIONS) do
      device:add_configured_attribute(attribute)
    end
  end
end

-- Emit a clear event after a delay, unless a newer zone status of the same sensor replaces it.
-- The timer is not cancelled, because cancel_timer cannot stop a callback that is already queued on the device thread.
local function emit_delayed_clear(device, timer_field, clear_event)
  local clear_timer
  clear_timer = device.thread:call_with_delay(6, function ()
    if device:get_field(timer_field) == clear_timer then
      device:emit_event(clear_event)
    end
  end)
  device:set_field(timer_field, clear_timer)
end

local function generate_event_from_zone_status(driver, device, zone_status, zigbee_message)
  local endpoint = zigbee_message.address_header.src_endpoint.value
  if endpoint == SmokeAlarmEndpoint then
    device:set_field(SMOKE_CLEAR_TIMER, nil)
    if zone_status:is_test_set() then
        device:emit_event(smokeDetector.smoke.tested())
    elseif zone_status:is_alarm1_set() then
      device:emit_event(smokeDetector.smoke.detected())
    else
      emit_delayed_clear(device, SMOKE_CLEAR_TIMER, smokeDetector.smoke.clear())
    end
  elseif endpoint == CarbonMonoxideEndpoint then
    device:set_field(CARBON_MONOXIDE_CLEAR_TIMER, nil)
    if zone_status:is_test_set() then
      device:emit_event(carbonMonoxide.carbonMonoxide.tested())
    elseif zone_status:is_alarm1_set() then
      device:emit_event(carbonMonoxide.carbonMonoxide.detected())
    else
      emit_delayed_clear(device, CARBON_MONOXIDE_CLEAR_TIMER, carbonMonoxide.carbonMonoxide.clear())
    end
  end
  if zone_status:is_tamper_set() then
    device:emit_event(tamperAlert.tamper.detected())
  else
    device:emit_event(tamperAlert.tamper.clear())
  end
end

local function ias_zone_status_change_handler(driver, device, zb_rx)
  local zone_status = zb_rx.body.zcl_body.zone_status
  generate_event_from_zone_status(driver, device, zone_status, zb_rx)
end

local function carbon_monoxide_measure_value_attr_handler(driver, device, attr_val, zb_rx)
  local co_value = attr_val.value
  if co_value <= 1 then
    co_value = co_value * 1000000
  else
    return
  end
  device:emit_event_for_endpoint(zb_rx.address_header.src_endpoint.value, carbonMonoxideMeasurement.carbonMonoxideLevel({value = co_value, unit = "ppm"}))
end

local function do_configure(driver, device)
  device:configure()
  local maxWarningDuration = get_current_max_warning_duration(device)
  device:send(IASWD.attributes.MaxDuration:write(device, maxWarningDuration):to_endpoint(0x23))

  device.thread:call_with_delay(5, function()
    device:refresh()
  end)
end

local function send_siren_command(device, warning_mode, warning_siren_level)
  local warning_duration = get_current_max_warning_duration(device)
  local siren_configuration

  siren_configuration = SirenConfiguration(0x00)
  siren_configuration:set_warning_mode(warning_mode)
  siren_configuration:set_siren_level(warning_siren_level)

  device:send(
          IASWD.server.commands.StartWarning(
                  device,
                  siren_configuration,
                  data_types.Uint16(warning_duration),
                  data_types.Uint8(0x00),
                  data_types.Enum8(0x00)
          )
  )
end

local function siren_switch_off_handler(driver, device, command)
  device:set_field(ALARM_COMMAND, alarm_command.OFF, {persist = true})
  send_siren_command(device, 0x00, 0x00)
end

local function siren_alarm_siren_handler(driver, device, command)
  device:set_field(ALARM_COMMAND, alarm_command.SIREN, {persist = true})
  send_siren_command(device, 0x01 , 0x01)

  local warningDurationDelay = get_current_max_warning_duration(device)

  device.thread:call_with_delay(warningDurationDelay, function() -- Send command to switch from siren to off in the app when the siren is done
    if(device:get_field(ALARM_COMMAND) == alarm_command.SIREN) then
      siren_switch_off_handler(driver, device, command)
    end
  end)
end

local emit_alarm_event = function(device, cmd)
  if cmd == alarm_command.OFF then
    device:emit_event(capabilities.alarm.alarm.off())
  elseif cmd == alarm_command.SIREN then
    device:emit_event(capabilities.alarm.alarm.siren())
  end
end

local default_response_handler = function(driver, device, zigbee_message)
  local is_success = zigbee_message.body.zcl_body.status.value
  local command = zigbee_message.body.zcl_body.cmd.value
  local alarm_ev = device:get_field(ALARM_COMMAND)

  if command == IASWD.server.commands.StartWarning.ID and is_success == Status.SUCCESS then
    if alarm_ev ~= alarm_command.OFF then
      emit_alarm_event(device, alarm_ev)
      local lastDuration = get_current_max_warning_duration(device)
      device.thread:call_with_delay(lastDuration, function(d)
        device:emit_event(capabilities.alarm.alarm.off())
      end)
    else
      emit_alarm_event(device,alarm_command.OFF)
    end
  end
end

local function info_changed(driver, device, event, args)
  for name, info in pairs(device.preferences) do
    if (device.preferences[name] ~= nil and args.old_st_store.preferences[name] ~= device.preferences[name]) then
      if (name == "maxWarningDuration") then
        local input = device.preferences.maxWarningDuration
        device:send(IASWD.attributes.MaxDuration:write(device, input))
      elseif (name == "temperatureSensitivity") then
        local sensitivity = device.preferences.temperatureSensitivity
        local temperatureSensitivity = math.floor(sensitivity * 100 + 0.5)
        device:send(TemperatureMeasurement.attributes.MeasuredValue:configure_reporting(device, 30, 600, temperatureSensitivity):to_endpoint(TEMPERATURE_ENDPOINT))
      end
    end
  end
end

local frient_smoke_carbon_monoxide = {
  NAME = "Frient Smoke Carbon Monoxide",
  lifecycle_handlers = {
    added = device_added,
    init = device_init,
    configure = do_configure,
    infoChanged = info_changed,
  },
  capability_handlers = {
    [alarm.ID] = {
      [alarm.commands.off.NAME] = siren_switch_off_handler,
      [alarm.commands.siren.NAME] = siren_alarm_siren_handler
    }
  },
  zigbee_handlers = {
    global = {
      [IASWD.ID] = {
        [zcl_global_commands.DEFAULT_RESPONSE_ID] = default_response_handler
      }
    },
    cluster = {
      [IASZone.ID] = {
        [IASZone.client.commands.ZoneStatusChangeNotification.ID] = ias_zone_status_change_handler
      }
    },
    attr = {
      [IASZone.ID] = {
        [IASZone.attributes.ZoneStatus.ID] = generate_event_from_zone_status
      },
      [CarbonMonoxideCluster.ID] = {
        [CarbonMonoxideCluster.attributes.MeasuredValue.ID] = carbon_monoxide_measure_value_attr_handler
      }
    }
  },
  can_handle = require("frient.can_handle"),
}

return frient_smoke_carbon_monoxide