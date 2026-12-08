-- Copyright 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

local test         = require "integration_test"
local t_utils      = require "integration_test.utils"
local capabilities = require "st.capabilities"
local zw           = require "st.zwave"
local constants    = require "lock_utils.constants"
local operations   = require "lock_utils.operations"
local zw_test_utils = require "integration_test.zwave_test_utils"

--- @type st.zwave.CommandClass.UserCode
local UserCode     = (require "st.zwave.CommandClass.UserCode")({ version = 1 })
local Configuration = (require "st.zwave.CommandClass.Configuration")({ version = 2 })
local Association = (require "st.zwave.CommandClass.Association")({ version = 1 })
local Basic = (require "st.zwave.CommandClass.Basic")({ version = 1 })
local Battery = (require "st.zwave.CommandClass.Battery")({ version = 1 })
local DoorLock = (require "st.zwave.CommandClass.DoorLock")({ version = 1 })

local PIN_LENGTH_FROM_DEVICE = "pinLengthFromDevice"

local zwave_lock_endpoints = {
  {
    command_classes = {
      { value = zw.BATTERY },
      { value = zw.DOOR_LOCK },
      { value = zw.USER_CODE },
      { value = zw.NOTIFICATION },
    }
  }
}

local mock_device = test.mock_device.build_test_zwave_device({
  profile                = t_utils.get_profile_definition("base-lock.yml"),
  _provisioning_state    = "TYPED",
  zwave_endpoints        = zwave_lock_endpoints,
  zwave_manufacturer_id  = 0x003B,
  zwave_product_type     = 0x0002,
  zwave_product_id       = 0x0469,
})

local function test_init()
  test.disable_startup_messages()
  test.mock_device.add_test_device(mock_device)
  mock_device:set_field(constants.DRIVER_STATE.SLGA_MIGRATED, true, {})
end
test.set_test_init_function(test_init)

local SCHLAGE_LOCK_CODE_LENGTH_PARAM = {number = 16, size = 1}

local function added()
  mock_device:set_field(constants.DRIVER_STATE.SLGA_MIGRATED, nil, {})
  test.socket.device_lifecycle:__queue_receive({ mock_device.id, "added" })
  test.socket.capability:__expect_send( mock_device:generate_test_message("main", capabilities.lockCodes.migrated(true,  { visibility = { displayed = false } })))

  test.socket.zwave:__expect_send(
    DoorLock:OperationGet({}):build_test_tx(mock_device.id)
  )
  test.socket.zwave:__expect_send(
    Battery:Get({}):build_test_tx(mock_device.id)
  )
  test.socket.zwave:__expect_send(
    UserCode:UsersNumberGet({}):build_test_tx(mock_device.id)
  )
  test.wait_for_events()
  assert(mock_device:get_field(constants.DRIVER_STATE.SLGA_MIGRATED) == true, "Device should be marked as migrated")
end

test.register_coroutine_test(
  "Configuration report should be handled",
  function()
    added()
    test.socket.zwave:__queue_receive({
      mock_device.id,
      Configuration:Report({
        parameter_number = SCHLAGE_LOCK_CODE_LENGTH_PARAM.number,
        configuration_value = 6
      })
    })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.lockCredentials.minPinCodeLen(6))
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.lockCredentials.maxPinCodeLen(6))
    )
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "First configuration report after the default PIN length should not wipe existing credentials",
  function()
    added()
    -- default (4-10) is in place; add a cached credential to confirm it survives the first real report
    mock_device:set_field(PIN_LENGTH_FROM_DEVICE, nil, {})
    local tables = require "lock_utils.tables"
    test.socket.capability:__set_channel_ordering("relaxed")
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.credentials({{ userIndex = 1, credentialIndex = 1, credentialType = "pin" }},
        { visibility = { displayed = false } })))
    tables.add_entry(mock_device, "credentials", { userIndex = 1, credentialIndex = 1, credentialType = "pin" })
    test.socket.zwave:__queue_receive({
      mock_device.id,
      Configuration:Report({ parameter_number = SCHLAGE_LOCK_CODE_LENGTH_PARAM.number, configuration_value = 6 })
    })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.lockCredentials.minPinCodeLen(6)))
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.lockCredentials.maxPinCodeLen(6)))
    test.wait_for_events()
    assert(#(tables.get_state(mock_device, "credentials") or {}) == 1, "credential must not be wiped")
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "Configuration report indicating code deletion should be handled",
  function()
    added()
    test.socket.zwave:__queue_receive({
      mock_device.id,
      Configuration:Report({
        parameter_number = SCHLAGE_LOCK_CODE_LENGTH_PARAM.number,
        configuration_value = 6
      })
    })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.lockCredentials.minPinCodeLen(6))
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.lockCredentials.maxPinCodeLen(6))
    )
    test.wait_for_events()
    test.socket.zwave:__queue_receive({
      mock_device.id,
      Configuration:Report({
        parameter_number = SCHLAGE_LOCK_CODE_LENGTH_PARAM.number,
        configuration_value = 4
      })
    })
    test.socket.capability:__set_channel_ordering("relaxed")
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main",
        capabilities.lockUsers.users({},
        { visibility = { displayed = false } })
      )
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main",
        capabilities.lockCredentials.credentials({},
        { visibility = { displayed = false } })
      )
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.lockCredentials.minPinCodeLen(4))
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.lockCredentials.maxPinCodeLen(4))
    )
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "User code report indicating master code is available should indicate code deletion",
  function()
    added()
    test.socket.zwave:__queue_receive({
      mock_device.id,
      UserCode:Report({
        user_identifier = 0,
        user_id_status = UserCode.user_id_status.AVAILABLE
      })
    })
    test.socket.capability:__set_channel_ordering("relaxed")
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main",
        capabilities.lockUsers.users({},
        { visibility = { displayed = false } })
      )
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main",
        capabilities.lockCredentials.credentials({},
        { visibility = { displayed = false } })
      )
    )
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "Device should send appropriate configuration messages",
  function()
    added()
    test.socket.device_lifecycle:__queue_receive({ mock_device.id, "doConfigure" })
    test.socket.zwave:__expect_send(
      zw_test_utils.zwave_test_build_send_command(
        mock_device,
        Configuration:Get({
          parameter_number = SCHLAGE_LOCK_CODE_LENGTH_PARAM.number
        })
      )
    )
    test.socket.zwave:__expect_send(
      zw_test_utils.zwave_test_build_send_command(
        mock_device,
        Association:Set({
          grouping_identifier = 2,
          node_ids = {}
        })
      )
    )
    mock_device:expect_metadata_update({ provisioning_state = "PROVISIONED" })
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "Basic Sets should result in an Association remove",
  function()
    added()
    test.socket.zwave:__queue_receive({
      mock_device.id,
      Basic:Set({
        value = 0x00
      })
    })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.lock.lock.unlocked({}))
    )
    test.socket.zwave:__expect_send(
      zw_test_utils.zwave_test_build_send_command(
        mock_device,
        Association:Remove({
          grouping_identifier = 1,
          node_ids = {}
        })
      )
    )
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "Masked occupied USER_CODE_REPORT during code sync advances to the next slot",
  function()
    mock_device:set_field(operations.PENDING_OPERATION, { command = constants.SYNC.CODES_FROM_LOCK, args = {}, busy_since = os.time(), token = 0 }, {})
    mock_device:set_field(constants.SYNC.CODE_INDEX, 1, {})

    test.socket.zwave:__queue_receive({
      mock_device.id,
      UserCode:Report({
        user_identifier = 1,
        user_id_status  = UserCode.user_id_status.ENABLED_GRANT_ACCESS,
        user_code       = "**********",
      }),
    })

    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.credentials(
          { { userIndex = 1, credentialIndex = 1, credentialType = "pin", credentialName = "Guest 1" } },
          { visibility = { displayed = false } }
        ))
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockUsers.users(
          { { userIndex = 1, userName = "Guest 1", userType = "guest" } },
          { visibility = { displayed = false } }
        ))
    )
    test.socket.zwave:__expect_send(
      UserCode:Get({ user_identifier = 2 }):build_test_tx(mock_device.id)
    )
    test.wait_for_events()
  end,
  { min_api_version = 15 }
)

-- The lock's PIN length is known, so an add is sent at once instead of after a Configuration Get.
local PIN_LENGTH_FROM_DEVICE = "pinLengthFromDevice"

local function expect_set_pin_code(user_identifier, user_code)
  test.socket.zwave:__expect_send(
    UserCode:Set({
      user_identifier = user_identifier,
      user_code       = user_code,
      user_id_status  = UserCode.user_id_status.ENABLED_GRANT_ACCESS,
    }):build_test_tx(mock_device.id)
  )
end

-- How the lock answers a Set it refuses because the PIN is already in use.
local function queue_set_rejected(user_identifier)
  test.socket.zwave:__queue_receive({
    mock_device.id,
    UserCode:Report({
      user_identifier = user_identifier,
      user_id_status  = UserCode.user_id_status.STATUS_NOT_AVAILABLE,
      user_code       = "0000\n\r",
    }),
  })
end

local function expect_command_result(command_name, status_code, extra)
  local result = { commandName = command_name, statusCode = status_code }
  for k, v in pairs(extra or {}) do result[k] = v end
  test.socket.capability:__expect_send(
    mock_device:generate_test_message("main",
      capabilities.lockCredentials.commandResult(result, { state_change = true, visibility = { displayed = false } }))
  )
end

local function add_credential(pin)
  test.socket.capability:__queue_receive({
    mock_device.id,
    { capability = capabilities.lockCredentials.ID, command = "addCredential", args = { 0, "guest", "pin", pin } },
  })
end

-- How the lock confirms a Set: the slot is reported occupied, with the code masked unless `user_code` is given.
local function queue_occupied_report(user_identifier, user_code)
  test.socket.zwave:__queue_receive({
    mock_device.id,
    UserCode:Report({
      user_identifier = user_identifier,
      user_id_status  = UserCode.user_id_status.ENABLED_GRANT_ACCESS,
      user_code       = user_code,
    }),
  })
end

local function queue_masked_occupied_report(user_identifier)
  queue_occupied_report(user_identifier, "**********")
end

local function update_credential(pin)
  test.socket.capability:__queue_receive({
    mock_device.id,
    { capability = capabilities.lockCredentials.ID, command = "updateCredential", args = { 1, 1, "pin", pin } },
  })
end

local function expect_guest_1_added()
  test.socket.capability:__expect_send(
    mock_device:generate_test_message("main",
      capabilities.lockCredentials.credentials(
        { { userIndex = 1, credentialIndex = 1, credentialType = "pin", credentialName = "Guest 1" } },
        { visibility = { displayed = false } }
      ))
  )
  test.socket.capability:__expect_send(
    mock_device:generate_test_message("main",
      capabilities.lockUsers.users(
        { { userIndex = 1, userName = "Guest 1", userType = "guest" } },
        { visibility = { displayed = false } }
      ))
  )
  expect_command_result("addCredential", "success", { userIndex = 1, credentialIndex = 1 })
end

test.register_coroutine_test(
  "addCredential: a STATUS_NOT_AVAILABLE answer for the new slot is a duplicate PIN, and nothing is added",
  function()
    mock_device:set_field(PIN_LENGTH_FROM_DEVICE, true, { persist = true })
    add_credential("1234")
    expect_set_pin_code(1, "1234")
    test.wait_for_events()

    queue_set_rejected(1)
    expect_command_result("addCredential", "duplicate")
    test.wait_for_events()

    -- the driver is no longer busy, and slot 1 is still free
    add_credential("5678")
    expect_set_pin_code(1, "5678")
    test.wait_for_events()
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "addCredential for an existing user: a STATUS_NOT_AVAILABLE answer keeps the user and adds no credential",
  function()
    mock_device:set_field(PIN_LENGTH_FROM_DEVICE, true, { persist = true })
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockUsers.ID, command = "addUser", args = { "Alice", "guest" } },
    })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockUsers.users(
          { { userIndex = 1, userName = "Alice", userType = "guest" } },
          { visibility = { displayed = false } }
        ))
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockUsers.commandResult(
          { commandName = "addUser", statusCode = "success", userIndex = 1 },
          { state_change = true, visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()

    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "addCredential", args = { 1, "guest", "pin", "1234" } },
    })
    expect_set_pin_code(1, "1234")
    test.wait_for_events()

    queue_set_rejected(1)
    expect_command_result("addCredential", "duplicate")
    test.wait_for_events()

    -- user 1 still exists and has no credential, so another PIN can be added for it
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "addCredential", args = { 1, "guest", "pin", "5678" } },
    })
    expect_set_pin_code(1, "5678")
    test.wait_for_events()
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "updateCredential: a STATUS_NOT_AVAILABLE answer is a duplicate PIN, and the credential is unchanged",
  function()
    mock_device:set_field(PIN_LENGTH_FROM_DEVICE, true, { persist = true })
    add_credential("1234")
    expect_set_pin_code(1, "1234")
    test.wait_for_events()

    queue_occupied_report(1, "1234\n\r")
    expect_guest_1_added()
    test.wait_for_events()

    update_credential("5678")
    expect_set_pin_code(1, "5678")
    test.wait_for_events()

    queue_set_rejected(1)
    expect_command_result("updateCredential", "duplicate")
    test.wait_for_events()

    -- the driver is no longer busy, so the update can be retried with another PIN
    update_credential("2468")
    expect_set_pin_code(1, "2468")
    test.wait_for_events()
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "addCredential: a masked occupied report for the new slot confirms the add",
  function()
    mock_device:set_field(PIN_LENGTH_FROM_DEVICE, true, { persist = true })
    add_credential("1234")
    expect_set_pin_code(1, "1234")
    test.wait_for_events()

    queue_masked_occupied_report(1)
    expect_guest_1_added()
    test.wait_for_events()

    -- slot 1 is now recorded, so the next add goes to slot 2 instead of overwriting it
    add_credential("5678")
    expect_set_pin_code(2, "5678")
    test.wait_for_events()
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "addCredential: a masked occupied report for another slot does not confirm the add",
  function()
    mock_device:set_field(PIN_LENGTH_FROM_DEVICE, true, { persist = true })
    add_credential("1234")
    expect_set_pin_code(1, "1234")
    test.wait_for_events()

    queue_masked_occupied_report(7)
    test.wait_for_events()
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "updateCredential: a masked occupied report for the slot confirms the update",
  function()
    mock_device:set_field(PIN_LENGTH_FROM_DEVICE, true, { persist = true })
    add_credential("1234")
    expect_set_pin_code(1, "1234")
    test.wait_for_events()
    queue_masked_occupied_report(1)
    expect_guest_1_added()
    test.wait_for_events()

    update_credential("5678")
    expect_set_pin_code(1, "5678")
    test.wait_for_events()

    queue_masked_occupied_report(1)
    expect_command_result("updateCredential", "success", { userIndex = 1, credentialIndex = 1 })
    test.wait_for_events()
  end,
  { min_api_version = 15 }
)

-- A blank code is not consumed as manufacturer-specific, so it confirms the add with or without the masked-code check.
test.register_coroutine_test(
  "addCredential: an occupied report with a blank code for the new slot confirms the add",
  function()
    mock_device:set_field(PIN_LENGTH_FROM_DEVICE, true, { persist = true })
    add_credential("1234")
    expect_set_pin_code(1, "1234")
    test.wait_for_events()

    queue_occupied_report(1, "")
    expect_guest_1_added()
    test.wait_for_events()
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "updateCredential: a masked occupied report for another slot does not confirm the update",
  function()
    mock_device:set_field(PIN_LENGTH_FROM_DEVICE, true, { persist = true })
    add_credential("1234")
    expect_set_pin_code(1, "1234")
    test.wait_for_events()
    queue_masked_occupied_report(1)
    expect_guest_1_added()
    test.wait_for_events()

    update_credential("5678")
    expect_set_pin_code(1, "5678")
    test.wait_for_events()

    -- not the slot being updated, so nothing is emitted
    queue_masked_occupied_report(7)
    test.wait_for_events()

    -- the update is still waiting, and the report for its own slot confirms it
    queue_masked_occupied_report(1)
    expect_command_result("updateCredential", "success", { userIndex = 1, credentialIndex = 1 })
    test.wait_for_events()
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "A masked occupied report with no command pending is ignored",
  function()
    queue_masked_occupied_report(4)
    test.wait_for_events()
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "An occupied report with the code in clear and no command pending is recorded out-of-band",
  function()
    queue_occupied_report(1, "1234\n\r")
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.credentials(
          { { userIndex = 1, credentialIndex = 1, credentialType = "pin", credentialName = "Guest 1" } },
          { visibility = { displayed = false } }
        ))
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockUsers.users(
          { { userIndex = 1, userName = "Guest 1", userType = "guest" } },
          { visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "A report that the master code slot is available clears all credentials and users",
  function()
    mock_device:set_field(PIN_LENGTH_FROM_DEVICE, true, { persist = true })
    add_credential("1234")
    expect_set_pin_code(1, "1234")
    test.wait_for_events()
    queue_masked_occupied_report(1)
    expect_guest_1_added()
    test.wait_for_events()

    test.socket.zwave:__queue_receive({
      mock_device.id,
      UserCode:Report({ user_identifier = 0, user_id_status = UserCode.user_id_status.AVAILABLE }),
    })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.credentials({}, { visibility = { displayed = false } }))
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockUsers.users({}, { visibility = { displayed = false } }))
    )
    test.wait_for_events()
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "deleteCredential: a masked occupied report for the slot shows the code is still there, and fails the delete",
  function()
    mock_device:set_field(PIN_LENGTH_FROM_DEVICE, true, { persist = true })
    add_credential("1234")
    expect_set_pin_code(1, "1234")
    test.wait_for_events()
    queue_masked_occupied_report(1)
    expect_guest_1_added()
    test.wait_for_events()

    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "deleteCredential", args = { 1, "pin" } },
    })
    test.socket.zwave:__expect_send(UserCode:Set({
      user_identifier = 1,
      user_id_status  = UserCode.user_id_status.AVAILABLE,
    }):build_test_tx(mock_device.id))
    test.wait_for_events()

    queue_masked_occupied_report(1)
    expect_command_result("deleteCredential", "failure")
    test.wait_for_events()
    assert(mock_device:get_field(operations.PENDING_OPERATION) == nil)
  end,
  { min_api_version = 15 }
)

test.run_registered_tests()
