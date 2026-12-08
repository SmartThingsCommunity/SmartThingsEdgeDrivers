-- Copyright 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

local socket = require "cosock.socket"

local capabilities = require "st.capabilities"
--- @type st.zwave.CommandClass
local cc = require "st.zwave.CommandClass"
--- @type st.zwave.CommandClass.Notification
local Notification = (require "st.zwave.CommandClass.Notification")({version=3})
--- @type st.zwave.CommandClass.UserCode
local UserCode = (require "st.zwave.CommandClass.UserCode")({version=1})
local TamperDefaults = require "st.zwave.defaults.tamperAlert"

local code_sync  = require "lock_utils.code_sync"
local consts     = require "lock_utils.constants"
local lock_utils = require "lock_utils.utils"
local operations = require "lock_utils.operations"
local tables     = require "lock_utils.tables"


local ZwaveHandlers = {}


-- [[ USER CODE COMMAND CLASS ]]

function ZwaveHandlers.user_code_report(driver, device, cmd)
  local credential_index = cmd.args.user_identifier
  local user_code_occupied = lock_utils.is_code_occupied(cmd)
  local user_code_available = cmd.args.user_id_status == UserCode.user_id_status.AVAILABLE

  if operations.pending_command(device) == consts.SYNC.CODES_FROM_LOCK then
    local code_index = device:get_field(consts.SYNC.CODE_INDEX)
    if code_index == nil then return end
    if credential_index < code_index then
      device.log.warn_with({ hub_logs = true }, "UserCode Report for index %s already processed, expected %s", credential_index, code_index)
      return -- return early if we've already processed this report.
    elseif credential_index ~= code_index then
      device.log.warn_with({ hub_logs = true }, "Unexpected UserCode Report for index %s, expected %s", credential_index, code_index)
      -- treat this as an unoccupied slot to continue the sync
      user_code_occupied = false
      user_code_available = true
    end
    code_sync.continue_code_sync(device, user_code_occupied, user_code_available)
  elseif user_code_occupied then
    operations.code_set(device, credential_index)
  elseif user_code_available then
    operations.code_cleared(device, credential_index)
  end
end

function ZwaveHandlers.users_number_report(driver, device, cmd)
  device:emit_event(capabilities.lockUsers.totalUsersSupported(
    cmd.args.supported_users, { state_change = true, visibility = { displayed = false } }))
  device:emit_event(capabilities.lockCredentials.pinUsersSupported(
    cmd.args.supported_users, { state_change = true, visibility = { displayed = false } }))
end


-- [[ NOTIFICATION COMMAND CLASS ]] --

function ZwaveHandlers.user_code_event_handler(driver, device, cmd)
  if cmd.args.notification_type ~= Notification.notification_type.ACCESS_CONTROL then
    return
  end
  -- zw event values
  local event = cmd.args.event
  local credential_index = tonumber(lock_utils.get_code_id_from_notification_event(
    cmd.args.event_parameter, cmd.args.v1_alarm_level))
  -- This type includes many lock-related events, way too many to list,
  -- including user code changes and door operations
  local access_control_event = Notification.event.access_control

  if event == access_control_event.ALL_USER_CODES_DELETED then
    operations.all_codes_cleared(device)
  elseif event == access_control_event.SINGLE_USER_CODE_DELETED then
    operations.code_cleared(device, credential_index)
  elseif event == access_control_event.NEW_USER_CODE_ADDED then
    operations.code_set(device, credential_index)
  elseif event == access_control_event.NEW_USER_CODE_NOT_ADDED_DUE_TO_DUPLICATE_CODE then
    operations.resolve(device, nil, operations.DUPLICATE)
  end
end

function ZwaveHandlers.door_operation_event_handler(driver, device, cmd)
  if cmd.args.notification_type ~= Notification.notification_type.ACCESS_CONTROL then
    return
  end
  -- zw event value
  local event = cmd.args.event
  -- This type includes many lock-related events, way too many to list,
  -- including user code changes and door operations
  local access_control_event = Notification.event.access_control
  -- send lock, unlock, or unknown event based on the event coded
  local capability_event
  if not (event >= access_control_event.MANUAL_LOCK_OPERATION and event <= access_control_event.LOCK_JAMMED) then
    return -- This is the subset of event kinds that we care about for door operation reporting
  elseif ((event >= access_control_event.MANUAL_LOCK_OPERATION and
        event <= access_control_event.KEYPAD_UNLOCK_OPERATION) or
        event == access_control_event.AUTO_LOCK_LOCKED_OPERATION) then
    -- even event codes are unlocks, odd event codes are locks
    local events = {[0] = capabilities.lock.lock.unlocked(), [1] = capabilities.lock.lock.locked()}
    capability_event = events[event & 1]
  elseif (event >= access_control_event.MANUAL_NOT_FULLY_LOCKED_OPERATION and
          event <= access_control_event.LOCK_JAMMED) then
    capability_event = capabilities.lock.lock.unknown()
  else
    return -- no lock event to send for this code
  end

  local access_control_event_capability_map = {
    [access_control_event.MANUAL_UNLOCK_OPERATION] = "manual",
    [access_control_event.MANUAL_LOCK_OPERATION] = "manual",
    [access_control_event.MANUAL_NOT_FULLY_LOCKED_OPERATION] = "manual",
    [access_control_event.RF_LOCK_OPERATION] = "command",
    [access_control_event.RF_UNLOCK_OPERATION] = "command",
    [access_control_event.RF_NOT_FULLY_LOCKED_OPERATION] = "command",
    [access_control_event.KEYPAD_LOCK_OPERATION] = "keypad",
    [access_control_event.KEYPAD_UNLOCK_OPERATION] = "keypad",
    [access_control_event.AUTO_LOCK_LOCKED_OPERATION] = "auto",
    [access_control_event.AUTO_LOCK_NOT_FULLY_LOCKED_OPERATION] = "auto"
  }

  capability_event.data = {}
  capability_event.data.method = access_control_event_capability_map[event]

  if (event == access_control_event.MANUAL_UNLOCK_OPERATION and cmd.args.event_parameter == 2) then
    capability_event.data.method = "keypad" -- some locks can distinguish being manually locked via keypad
  elseif (event == access_control_event.KEYPAD_LOCK_OPERATION or event == access_control_event.KEYPAD_UNLOCK_OPERATION) then
    local code_id = tonumber(lock_utils.get_code_id_from_notification_event(
      cmd.args.event_parameter, cmd.args.v1_alarm_level))    -- Look up stored lockUsers data if applicable
    if device:supports_capability(capabilities.lockUsers) then
      local credential = tables.find_entry(device, "credentials", code_id)
      if credential then
        local user = tables.find_entry(device, "users", credential.userIndex)
        capability_event.data.userIndex = credential.userIndex
        if user then
          capability_event.data.userName = user.userName
          capability_event.data.userType = user.userType
        end
      else
        capability_event.data.userIndex = code_id
      end
    end
  end

  -- Delay timer logic to handle duplicate lock state reports
  if device:get_latest_state(
    "main",
    capabilities.lock.ID,
    capabilities.lock.lock.ID) == capability_event.value.value then
    local preceding_event_time = device:get_field(consts.DELAY_LOCK_EVENT) or 0
    local time_diff = socket.gettime() - preceding_event_time
    if time_diff < consts.MAX_DELAY then
      device:set_field(consts.DELAY_LOCK_EVENT, time_diff)
    end
  end

  local timer = device:get_field(consts.DELAY_LOCK_EVENT_TIMER)
  if timer ~= nil then
    device.thread:cancel_timer(timer)
    device:set_field(consts.DELAY_LOCK_EVENT_TIMER, nil)
  end

  device:emit_event(capability_event)
end

function ZwaveHandlers.notification_report(driver, device, cmd)
  ZwaveHandlers.user_code_event_handler(driver, device, cmd)
  ZwaveHandlers.door_operation_event_handler(driver, device, cmd)
  -- Tamper events handled by default tamper handler
  TamperDefaults.zwave_handlers[cc.NOTIFICATION][Notification.REPORT](driver, device, cmd)
end


-- [[ TIME COMMAND CLASS ]] --

function ZwaveHandlers.time_get_handler(driver, device, cmd)
  local Time = (require "st.zwave.CommandClass.Time")({ version = 1 })
  local time = os.date("*t")
  device:send_to_component(
    Time:Report({
      hour_local_time = time.hour,
      minute_local_time = time.min,
      second_local_time = time.sec
    }),
    device:endpoint_to_component(cmd.src_channel)
  )
end

function ZwaveHandlers.date_get_handler(driver, device, cmd)
  local Time = (require "st.zwave.CommandClass.Time")({ version = 1 })
  local time = os.date("*t")
  device:send_to_component(
    Time:DateReport({
      year = time.year,
      month = time.month,
      day = time.day
    }),
    device:endpoint_to_component(cmd.src_channel)
  )
end

return ZwaveHandlers
