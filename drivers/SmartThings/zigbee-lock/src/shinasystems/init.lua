-- Copyright 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

local capabilities      = require "st.capabilities"
local clusters          = require "st.zigbee.zcl.clusters"
local device_management = require "st.zigbee.device_management"

local consts          = require "lock_utils.constants"
local lock_utils      = require "lock_utils.utils"
local tables          = require "lock_utils.tables"
local zigbee_handlers = require "lock_handlers.zigbee_responses"

local Alarms             = clusters.Alarms
local DoorLock           = clusters.DoorLock
local PowerConfiguration = clusters.PowerConfiguration
local DoorState          = DoorLock.attributes.DoorState

local PIN_USERS_SUPPORTED = 1
local PIN_USER_ID = 1

local function device_init(driver, device)
  driver.lifecycle_handlers.init(driver, device)
  -- The DLM-300Z does not report the "not fully locked" or "unknown" state
  if device:get_latest_state("main", capabilities.lock.ID, capabilities.lock.supportedLockValues.NAME) == nil then
    device:emit_event(capabilities.lock.supportedLockValues({ "locked", "unlocked" }, { visibility = { displayed = false } }))
  end
  -- It only reports whether its door is open or closed
  if device:supports_capability(capabilities.doorState) and
    device:get_latest_state("main", capabilities.doorState.ID, capabilities.doorState.supportedDoorStates.NAME) == nil then
    device:emit_event(capabilities.doorState.supportedDoorStates({ "open", "closed" }, { visibility = { displayed = false } }))
  end
  -- The DLM-300Z has a single PIN, at the user ID 1, and a SetPINCode must not be sent to it for
  -- any other user ID. Without these states the number of PINs defaults to 20, so they are set
  -- here in case the response to the read of NumberOfPINUsersSupported is lost.
  if device:get_latest_state("main", capabilities.lockCredentials.ID, capabilities.lockCredentials.pinUsersSupported.NAME) == nil then
    device:emit_event(capabilities.lockCredentials.pinUsersSupported(PIN_USERS_SUPPORTED, { visibility = { displayed = false } }))
  end
  if device:get_latest_state("main", capabilities.lockUsers.ID, capabilities.lockUsers.totalUsersSupported.NAME) == nil then
    device:emit_event(capabilities.lockUsers.totalUsersSupported(PIN_USERS_SUPPORTED, { visibility = { displayed = false } }))
  end
end

local function do_configure(driver, device)
  local hub_eui = driver.environment_info.hub_zigbee_eui

  device:send(device_management.build_bind_request(device, PowerConfiguration.ID, hub_eui))
  device:send(PowerConfiguration.attributes.BatteryPercentageRemaining:configure_reporting(device, 600, 21600, 1))

  device:send(device_management.build_bind_request(device, DoorLock.ID, hub_eui))
  device:send(DoorLock.attributes.LockState:configure_reporting(device, 0, 3600, 0))
  device:send(DoorState:configure_reporting(device, 0, 3600))

  device:send(device_management.build_bind_request(device, Alarms.ID, hub_eui))
  -- The DLM-300Z reports when the change is greater than or equal to the reportable change, not
  -- only when it exceeds it. With a reportable change of 0 it therefore reports the AlarmCount
  -- every second, so the reportable change is set to 1.
  device:send(Alarms.attributes.AlarmCount:configure_reporting(device, 0, 21600, 1))

  device:emit_event(capabilities.battery.type("AA"))
  device:emit_event(capabilities.battery.quantity(4))
end

local function finish_delete_all(device, succeeded)
  local status = succeeded and consts.COMMAND_RESULT.SUCCESS or consts.COMMAND_RESULT.FAILURE
  local users_too = device:get_field(consts.DRIVER_STATE.COMMAND_IN_PROGRESS) == consts.LOCK_USERS.DELETE_ALL
  if succeeded then
    if users_too then
      tables.delete_all_entries(device, "users")
    else
      -- The user of a deleted PIN is deleted with it, as it is when a single credential is deleted.
      -- Otherwise the only user slot of the DLM-300Z stays taken by a user that has no PIN.
      for _, credential in ipairs(tables.get_state(device, "credentials") or {}) do
        tables.delete_entry(device, "users", credential.userIndex)
      end
    end
    tables.delete_all_entries(device, "credentials")
  end
  if users_too then
    lock_utils.emit_command_result(device, capabilities.lockUsers, consts.LOCK_USERS.DELETE_ALL, status)
  end
  lock_utils.emit_command_result(device, capabilities.lockCredentials, consts.LOCK_CREDENTIALS.DELETE_ALL, status)
  lock_utils.clear_busy_state(device)
end

-- The DLM-300Z has a single PIN, which is a regular user PIN and not a master code. As the
-- DLM-300Z does not support ClearAllPINCodes, that PIN is cleared instead. It is cleared even
-- when no credential is known, as ClearAllPINCodes would be, so that a PIN the driver has lost
-- track of does not stay in the lock.
local function delete_all_credentials(driver, device, command)
  if device:get_field(consts.DRIVER_STATE.COMMAND_IN_PROGRESS) ~= consts.LOCK_USERS.DELETE_ALL then
    if lock_utils.is_device_busy(device) then
      lock_utils.emit_command_result(device, capabilities.lockCredentials, consts.LOCK_CREDENTIALS.DELETE_ALL, consts.COMMAND_RESULT.BUSY)
      return
    end
    lock_utils.set_busy_state(device, consts.LOCK_CREDENTIALS.DELETE_ALL, command.args)
  end

  device:send(DoorLock.attributes.SendPINOverTheAir:write(device, true))
  device:send(DoorLock.server.commands.ClearPINCode(device, PIN_USER_ID))
end

-- The response to the ClearPINCode that was sent to delete all the credentials
local function clear_pin_code_response(driver, device, zb_rx)
  local command_in_progress = device:get_field(consts.DRIVER_STATE.COMMAND_IN_PROGRESS)
  if command_in_progress == consts.LOCK_USERS.DELETE_ALL or command_in_progress == consts.LOCK_CREDENTIALS.DELETE_ALL then
    finish_delete_all(device, zb_rx.body.zcl_body.status.value == DoorLock.types.DrlkPassFailStatus.PASS)
  else
    zigbee_handlers.clear_pin_code_response(driver, device, zb_rx)
  end
end

local function door_state_handler(driver, device, value)
  if value.value == DoorState.OPEN then
    device:emit_event(capabilities.doorState.doorState.open())
  elseif value.value == DoorState.CLOSED then
    device:emit_event(capabilities.doorState.doorState.closed())
  end
end

local shinasystems_lock_driver = {
  NAME = "ShinaSystem Lock",
  lifecycle_handlers = {
    init = device_init,
    doConfigure = do_configure,
  },
  capability_handlers = {
    [capabilities.lockCredentials.ID] = {
      [capabilities.lockCredentials.commands.deleteAllCredentials.NAME] = delete_all_credentials,
    },
  },
  zigbee_handlers = {
    cluster = {
      [DoorLock.ID] = {
        [DoorLock.client.commands.ClearPINCodeResponse.ID] = clear_pin_code_response,
      }
    },
    attr = {
      [DoorLock.ID] = {
        [DoorState.ID] = door_state_handler,
      }
    }
  },
  can_handle = require("shinasystems.can_handle"),
}

return shinasystems_lock_driver
