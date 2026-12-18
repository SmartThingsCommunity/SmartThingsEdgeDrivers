-- Copyright 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0
--
-- Integration tests for the ShinaSystem DLM-300Z sub-driver. Its profile has lockUsers/lockCredentials
-- and doorState, but not the deprecated lockCodes. A newly joined device is migrated by the default
-- added handler, and only a migrated device is handled by the sub-driver.

local test              = require "integration_test"
local zigbee_test_utils = require "integration_test.zigbee_test_utils"
local t_utils           = require "integration_test.utils"

local capabilities       = require "st.capabilities"
local clusters           = require "st.zigbee.zcl.clusters"
local DoorLock           = clusters.DoorLock
local PowerConfiguration = clusters.PowerConfiguration
local Alarms             = clusters.Alarms
local constants          = require "lock_utils.constants"

local DoorState = DoorLock.attributes.DoorState

local function build_mock_device(provisioning_state)
  return test.mock_device.build_test_zigbee_device({
    profile = t_utils.get_profile_definition("base-lock-door-state.yml"),
    _provisioning_state = provisioning_state,
    zigbee_endpoints = {
      [1] = {
        id = 1,
        manufacturer = "ShinaSystem",
        model = "DLM-300Z",
        server_clusters = { 0x0000, 0x0001, 0x0009, 0x0101 }
      }
    }
  })
end

local mock_device = build_mock_device()
-- a freshly fingerprinted device
local mock_device_typed = build_mock_device("TYPED")

zigbee_test_utils.prepare_zigbee_env_info()

local function make_test_init(device, migrated)
  return function()
    test.disable_startup_messages()
    test.mock_device.add_test_device(device)
    if migrated then
      device:set_field(constants.DRIVER_STATE.SLGA_MIGRATED, true, { persist = true })
    end
  end
end

test.set_test_init_function(make_test_init(mock_device, true))

-- the refresh of a device that has no PIN code length or number of PIN users state yet
local function expect_refresh(device)
  device = device or mock_device
  test.socket.zigbee:__expect_send({ device.id, PowerConfiguration.attributes.BatteryPercentageRemaining:read(device) })
  test.socket.zigbee:__expect_send({ device.id, DoorLock.attributes.LockState:read(device) })
  test.socket.zigbee:__expect_send({ device.id, Alarms.attributes.AlarmCount:read(device) })
  test.socket.zigbee:__expect_send({ device.id, DoorState:read(device) })
  test.socket.zigbee:__expect_send({ device.id, DoorLock.attributes.MaxPINCodeLength:read(device) })
  test.socket.zigbee:__expect_send({ device.id, DoorLock.attributes.MinPINCodeLength:read(device) })
  test.socket.zigbee:__expect_send({ device.id, DoorLock.attributes.NumberOfPINUsersSupported:read(device) })
end

-- the messages of the first init: the default handler reports the PIN support and the lock commands
-- and reads the number of PINs, as it is not reported yet, and the sub-driver reports the lock states,
-- the door states and the single PIN of the DLM-300Z
local function expect_init_events()
  test.socket.zigbee:__expect_send({ mock_device.id, DoorLock.attributes.NumberOfPINUsersSupported:read(mock_device) })
  test.socket.capability:__expect_send(
    mock_device:generate_test_message("main",
      capabilities.lockCredentials.supportedCredentials({ "pin" }, { visibility = { displayed = false } }))
  )
  test.socket.capability:__expect_send(
    mock_device:generate_test_message("main",
      capabilities.lock.supportedLockCommands({ "lock", "unlock" }, { visibility = { displayed = false } }))
  )
  test.socket.capability:__expect_send(
    mock_device:generate_test_message("main",
      capabilities.lock.supportedLockValues({ "locked", "unlocked" }, { visibility = { displayed = false } }))
  )
  test.socket.capability:__expect_send(
    mock_device:generate_test_message("main",
      capabilities.doorState.supportedDoorStates({ "open", "closed" }, { visibility = { displayed = false } }))
  )
  test.socket.capability:__expect_send(
    mock_device:generate_test_message("main", capabilities.lockCredentials.pinUsersSupported(1, { visibility = { displayed = false } }))
  )
  test.socket.capability:__expect_send(
    mock_device:generate_test_message("main", capabilities.lockUsers.totalUsersSupported(1, { visibility = { displayed = false } }))
  )
end

-- the DLM-300Z reports a single PIN user
local function receive_number_of_pin_users()
  test.socket.zigbee:__queue_receive({
    mock_device.id,
    DoorLock.attributes.NumberOfPINUsersSupported:build_test_attr_report(mock_device, 1)
  })
  test.socket.capability:__expect_send(
    mock_device:generate_test_message("main", capabilities.lockCredentials.pinUsersSupported(1, { visibility = { displayed = false } }))
  )
  test.socket.capability:__expect_send(
    mock_device:generate_test_message("main", capabilities.lockUsers.totalUsersSupported(1, { visibility = { displayed = false } }))
  )
end

local function expect_get_pin(index)
  test.socket.zigbee:__expect_send({ mock_device.id, DoorLock.server.commands.GetPINCode(mock_device, index) })
end

local function receive_get_pin_response(index, user_status, pin)
  test.socket.zigbee:__queue_receive({
    mock_device.id,
    DoorLock.client.commands.GetPINCodeResponse.build_test_rx(mock_device,
      index, user_status, DoorLock.types.DrlkUserType.UNRESTRICTED_USER, pin),
  })
end

local command_result_opts = { state_change = true, visibility = { displayed = false } }
local hidden = { visibility = { displayed = false } }

local function expect_users(users)
  test.socket.capability:__expect_send(mock_device:generate_test_message("main", capabilities.lockUsers.users(users, hidden)))
end

local function expect_credentials(credentials)
  test.socket.capability:__expect_send(
    mock_device:generate_test_message("main", capabilities.lockCredentials.credentials(credentials, hidden))
  )
end

local function expect_command_result(capability, result)
  test.socket.capability:__expect_send(
    mock_device:generate_test_message("main", capability.commandResult(result, command_result_opts))
  )
end

-- the init, then a PIN is added for a new user. The DLM-300Z does not report its number of PIN
-- users here, as the single PIN must be kept without that report as well.
local function init_and_add_pin()
  test.socket.device_lifecycle:__queue_receive({ mock_device.id, "init" })
  expect_init_events()
  test.wait_for_events()

  test.socket.capability:__queue_receive({
    mock_device.id,
    { capability = capabilities.lockCredentials.ID, command = "addCredential", args = { 0, "guest", "pin", "1234" } },
  })
  test.socket.zigbee:__expect_send({
    mock_device.id,
    DoorLock.server.commands.SetPINCode(mock_device,
      1, DoorLock.types.DrlkUserStatus.OCCUPIED_ENABLED, DoorLock.types.DrlkUserType.UNRESTRICTED_USER, "1234"),
  })
  test.wait_for_events()

  test.socket.zigbee:__queue_receive({
    mock_device.id,
    DoorLock.client.commands.SetPINCodeResponse.build_test_rx(mock_device, DoorLock.types.DrlkSetCodeStatus.SUCCESS),
  })
  expect_credentials({ { userIndex = 1, credentialIndex = 1, credentialType = "pin", credentialName = "Guest 1" } })
  expect_users({ { userIndex = 1, userName = "Guest 1", userType = "guest" } })
  expect_command_result(capabilities.lockCredentials,
    { commandName = "addCredential", statusCode = "success", userIndex = 1, credentialIndex = 1 })
  test.wait_for_events()
end

local function expect_clear_pin()
  test.socket.zigbee:__expect_send({ mock_device.id, DoorLock.attributes.SendPINOverTheAir:write(mock_device, true) })
  test.socket.zigbee:__expect_send({ mock_device.id, DoorLock.server.commands.ClearPINCode(mock_device, 1) })
end

local function receive_clear_pin_response(status)
  test.socket.zigbee:__queue_receive({
    mock_device.id, DoorLock.client.commands.ClearPINCodeResponse.build_test_rx(mock_device, status)
  })
end

-- ============================================================================
-- DoorState attribute
-- ============================================================================

test.register_coroutine_test(
  "DoorState report should be handled as a doorState event",
  function()
    test.socket.zigbee:__queue_receive({ mock_device.id, DoorState:build_test_attr_report(mock_device, DoorState.OPEN) })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.doorState.doorState.open())
    )
    test.wait_for_events()

    test.socket.zigbee:__queue_receive({ mock_device.id, DoorState:build_test_attr_report(mock_device, DoorState.CLOSED) })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.doorState.doorState.closed())
    )
    test.wait_for_events()

    -- error states are neither open nor closed, so no event is expected
    test.socket.zigbee:__queue_receive({ mock_device.id, DoorState:build_test_attr_report(mock_device, DoorState.ERROR_JAMMED) })
    test.wait_for_events()
  end
)

-- ============================================================================
-- refresh command
-- ============================================================================

test.register_coroutine_test(
  "Refresh should also read the DoorState, as the profile has doorState",
  function()
    test.socket.capability:__queue_receive({
      mock_device.id, { capability = "refresh", component = "main", command = "refresh", args = {} }
    })
    expect_refresh()
    test.wait_for_events()
  end
)

-- ============================================================================
-- doConfigure
-- ============================================================================

test.register_coroutine_test(
  "doConfigure should configure the DLM-300Z reporting",
  function()
    test.socket.zigbee:__set_channel_ordering("relaxed")
    test.socket.device_lifecycle:__queue_receive({ mock_device.id, "doConfigure" })
    test.socket.zigbee:__expect_send({
      mock_device.id,
      zigbee_test_utils.build_bind_request(mock_device, zigbee_test_utils.mock_hub_eui, PowerConfiguration.ID),
    })
    test.socket.zigbee:__expect_send({
      mock_device.id,
      PowerConfiguration.attributes.BatteryPercentageRemaining:configure_reporting(mock_device, 600, 21600, 1),
    })
    test.socket.zigbee:__expect_send({
      mock_device.id,
      zigbee_test_utils.build_bind_request(mock_device, zigbee_test_utils.mock_hub_eui, DoorLock.ID),
    })
    test.socket.zigbee:__expect_send({
      mock_device.id,
      DoorLock.attributes.LockState:configure_reporting(mock_device, 0, 3600, 0),
    })
    test.socket.zigbee:__expect_send({
      mock_device.id,
      zigbee_test_utils.build_bind_request(mock_device, zigbee_test_utils.mock_hub_eui, Alarms.ID),
    })
    test.socket.zigbee:__expect_send({
      mock_device.id,
      Alarms.attributes.AlarmCount:configure_reporting(mock_device, 0, 21600, 1),
    })
    test.socket.zigbee:__expect_send({ mock_device.id, DoorState:configure_reporting(mock_device, 0, 3600) })
    test.socket.capability:__expect_send(mock_device:generate_test_message("main", capabilities.battery.type("AA")))
    test.socket.capability:__expect_send(mock_device:generate_test_message("main", capabilities.battery.quantity(4)))
    mock_device:expect_metadata_update({ provisioning_state = "PROVISIONED" })
    test.wait_for_events()
  end
)

-- ============================================================================
-- migration to lockUsers/lockCredentials
-- ============================================================================

test.register_coroutine_test(
  "added: a newly joined device should be migrated by the default handler, though its profile has no lockCodes",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_device_typed.id, "added" })
    expect_refresh(mock_device_typed)
    test.wait_for_events()

    assert(mock_device_typed:get_field(constants.DRIVER_STATE.SLGA_MIGRATED) == true, "the device should be migrated")
  end,
  { test_init = make_test_init(mock_device_typed, false) }
)

test.register_coroutine_test(
  "init: a device that was not migrated should be left to the legacy handlers, and not be migrated",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_device.id, "init" })
    test.wait_for_events()

    assert(mock_device:get_field(constants.DRIVER_STATE.SLGA_MIGRATED) == nil, "the device should not be migrated")
  end,
  { test_init = make_test_init(mock_device, false) }
)

test.register_coroutine_test(
  "init: a migrated device should report what the DLM-300Z supports only when it is not reported yet",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_device.id, "init" })
    expect_init_events()
    test.wait_for_events()

    -- only the PIN support is reported again by the default handler, and the number of PINs is not read again
    test.socket.device_lifecycle:__queue_receive({ mock_device.id, "init" })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.supportedCredentials({ "pin" }, { visibility = { displayed = false } }))
    )
    test.wait_for_events()
  end
)

test.register_coroutine_test(
  "init: the code sync of the default handler should end at the single PIN of the DLM-300Z",
  function()
    test.timer.__create_and_queue_test_time_advance_timer(15, "oneshot")
    test.socket.device_lifecycle:__queue_receive({ mock_device.id, "init" })
    expect_init_events()
    test.wait_for_events()

    -- the sync starts at the programming code, which the DLM-300Z does not have
    test.mock_time.advance_time(15)
    test.socket.zigbee:__expect_send({ mock_device.id, DoorLock.attributes.SendPINOverTheAir:write(mock_device, true) })
    expect_get_pin(0)
    test.wait_for_events()

    receive_get_pin_response(0, DoorLock.types.DrlkUserStatus.AVAILABLE, "")
    expect_get_pin(1)
    test.wait_for_events()

    -- no PIN is requested after the single PIN
    receive_get_pin_response(1, DoorLock.types.DrlkUserStatus.OCCUPIED_ENABLED, "1234")
    expect_credentials({ { userIndex = 1, credentialIndex = 1, credentialType = "pin", credentialName = "Guest 1" } })
    expect_users({ { userIndex = 1, userName = "Guest 1", userType = "guest" } })
    test.wait_for_events()

    assert(mock_device:get_field(constants.SYNC.CODES_SYNCED) == constants.SYNC.CODES_SYNC_VERSION,
      "the code sync should be completed")
  end
)

test.register_coroutine_test(
  "NumberOfPINUsersSupported should not switch the device to the base-lock profile, as the profile has lockCredentials",
  function()
    receive_number_of_pin_users()
    test.wait_for_events()
  end
)

test.register_coroutine_test(
  "A second credential should be refused without the NumberOfPINUsersSupported report, as the DLM-300Z has a single PIN",
  function()
    init_and_add_pin()

    -- no SetPINCode is sent for a second credential
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "addCredential", args = { 0, "guest", "pin", "5678" } },
    })
    expect_command_result(capabilities.lockCredentials,
      { commandName = "addCredential", statusCode = "resourceExhausted" })
    test.wait_for_events()
  end
)

-- ============================================================================
-- deleteAllCredentials / deleteAllUsers: the DLM-300Z does not support ClearAllPINCodes
-- ============================================================================

test.register_coroutine_test(
  "deleteAllCredentials should clear the single PIN instead of sending a ClearAllPINCodes, and delete its user",
  function()
    init_and_add_pin()

    test.socket.capability:__queue_receive({
      mock_device.id, { capability = capabilities.lockCredentials.ID, command = "deleteAllCredentials", args = {} }
    })
    expect_clear_pin()
    test.wait_for_events()

    receive_clear_pin_response(DoorLock.types.DrlkPassFailStatus.PASS)
    expect_users({})
    expect_credentials({})
    expect_command_result(capabilities.lockCredentials,
      { commandName = "deleteAllCredentials", statusCode = "success" })
    test.wait_for_events()

    -- the user slot is free again, so the next PIN is added for user 1
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "addCredential", args = { 0, "guest", "pin", "5678" } },
    })
    test.socket.zigbee:__expect_send({
      mock_device.id,
      DoorLock.server.commands.SetPINCode(mock_device,
        1, DoorLock.types.DrlkUserStatus.OCCUPIED_ENABLED, DoorLock.types.DrlkUserType.UNRESTRICTED_USER, "5678"),
    })
    test.wait_for_events()
  end
)

test.register_coroutine_test(
  "deleteAllUsers should clear the single PIN, then report the result of both capabilities",
  function()
    init_and_add_pin()

    test.socket.capability:__queue_receive({
      mock_device.id, { capability = capabilities.lockUsers.ID, command = "deleteAllUsers", args = {} }
    })
    expect_clear_pin()
    test.wait_for_events()

    receive_clear_pin_response(DoorLock.types.DrlkPassFailStatus.PASS)
    expect_users({})
    expect_credentials({})
    expect_command_result(capabilities.lockUsers, { commandName = "deleteAllUsers", statusCode = "success" })
    expect_command_result(capabilities.lockCredentials,
      { commandName = "deleteAllCredentials", statusCode = "success" })
    test.wait_for_events()
  end
)

test.register_coroutine_test(
  "deleteAllCredentials should clear the PIN of the lock even when no credential is known",
  function()
    test.socket.capability:__queue_receive({
      mock_device.id, { capability = capabilities.lockCredentials.ID, command = "deleteAllCredentials", args = {} }
    })
    expect_clear_pin()
    test.wait_for_events()

    receive_clear_pin_response(DoorLock.types.DrlkPassFailStatus.PASS)
    expect_credentials({})
    expect_command_result(capabilities.lockCredentials,
      { commandName = "deleteAllCredentials", statusCode = "success" })
    test.wait_for_events()
  end
)

test.register_coroutine_test(
  "deleteAllUsers should clear the PIN of the lock even when the user has no credential",
  function()
    test.socket.capability:__queue_receive({
      mock_device.id, { capability = capabilities.lockUsers.ID, command = "addUser", args = { "Guest", "guest" } }
    })
    expect_users({ { userIndex = 1, userName = "Guest", userType = "guest" } })
    expect_command_result(capabilities.lockUsers, { commandName = "addUser", statusCode = "success", userIndex = 1 })
    test.wait_for_events()

    test.socket.capability:__queue_receive({
      mock_device.id, { capability = capabilities.lockUsers.ID, command = "deleteAllUsers", args = {} }
    })
    expect_clear_pin()
    test.wait_for_events()

    receive_clear_pin_response(DoorLock.types.DrlkPassFailStatus.PASS)
    expect_users({})
    expect_credentials({})
    expect_command_result(capabilities.lockUsers, { commandName = "deleteAllUsers", statusCode = "success" })
    expect_command_result(capabilities.lockCredentials,
      { commandName = "deleteAllCredentials", statusCode = "success" })
    test.wait_for_events()
  end
)

test.register_coroutine_test(
  "deleteAllCredentials should report a failure and keep the credential when the PIN is not cleared",
  function()
    init_and_add_pin()

    test.socket.capability:__queue_receive({
      mock_device.id, { capability = capabilities.lockCredentials.ID, command = "deleteAllCredentials", args = {} }
    })
    expect_clear_pin()
    test.wait_for_events()

    receive_clear_pin_response(DoorLock.types.DrlkPassFailStatus.FAIL)
    expect_command_result(capabilities.lockCredentials,
      { commandName = "deleteAllCredentials", statusCode = "failure" })
    test.wait_for_events()

    -- the credential is still there, so it is cleared again by the next command
    test.socket.capability:__queue_receive({
      mock_device.id, { capability = capabilities.lockCredentials.ID, command = "deleteAllCredentials", args = {} }
    })
    expect_clear_pin()
    test.wait_for_events()
  end
)

test.register_coroutine_test(
  "deleteAllCredentials should report busy while another command is in progress",
  function()
    -- the lock has not answered the SetPINCode yet
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "addCredential", args = { 0, "guest", "pin", "1234" } },
    })
    test.socket.zigbee:__expect_send({
      mock_device.id,
      DoorLock.server.commands.SetPINCode(mock_device,
        1, DoorLock.types.DrlkUserStatus.OCCUPIED_ENABLED, DoorLock.types.DrlkUserType.UNRESTRICTED_USER, "1234"),
    })
    test.wait_for_events()

    test.socket.capability:__queue_receive({
      mock_device.id, { capability = capabilities.lockCredentials.ID, command = "deleteAllCredentials", args = {} }
    })
    expect_command_result(capabilities.lockCredentials, { commandName = "deleteAllCredentials", statusCode = "busy" })
    test.wait_for_events()
  end
)

-- ============================================================================
-- ClearPINCodeResponse of a single credential: still handled by the default handler
-- ============================================================================

test.register_coroutine_test(
  "deleteCredential should still be handled by the default handler of the ClearPINCodeResponse",
  function()
    init_and_add_pin()

    test.socket.capability:__queue_receive({
      mock_device.id, { capability = capabilities.lockCredentials.ID, command = "deleteCredential", args = { 1, "pin" } }
    })
    expect_clear_pin()
    test.wait_for_events()

    receive_clear_pin_response(DoorLock.types.DrlkPassFailStatus.PASS)
    expect_credentials({})
    expect_users({})
    expect_command_result(capabilities.lockCredentials,
      { commandName = "deleteCredential", statusCode = "success", credentialIndex = 1, userIndex = 1 })
    test.wait_for_events()
  end
)

test.register_coroutine_test(
  "deleteUser should still be handled by the default handler of the ClearPINCodeResponse",
  function()
    init_and_add_pin()

    -- deleteUser injects a deleteCredential for the PIN of the user
    test.socket.capability:__queue_receive({
      mock_device.id, { capability = capabilities.lockUsers.ID, command = "deleteUser", args = { 1 } }
    })
    expect_clear_pin()
    test.wait_for_events()

    receive_clear_pin_response(DoorLock.types.DrlkPassFailStatus.PASS)
    expect_credentials({})
    expect_users({})
    expect_command_result(capabilities.lockUsers, { commandName = "deleteUser", statusCode = "success", userIndex = 1 })
    expect_command_result(capabilities.lockCredentials,
      { commandName = "deleteCredential", statusCode = "success", credentialIndex = 1, userIndex = 1 })
    test.wait_for_events()
  end
)

test.run_registered_tests()
