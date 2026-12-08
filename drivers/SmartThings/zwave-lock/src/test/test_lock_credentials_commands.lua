-- Copyright 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0
--
-- Integration tests for the lockCredentials capability commands:
--   addCredential, updateCredential, deleteCredential, deleteAllCredentials

local test              = require "integration_test"
local t_utils           = require "integration_test.utils"
local capabilities      = require "st.capabilities"
local json              = require "st.json"
local zw                = require "st.zwave"
local table_utils       = require "lock_utils.tables"
local constants         = require "lock_utils.constants"
local operations        = require "lock_utils.operations"
local Notification      = (require "st.zwave.CommandClass.Notification")({ version = 3 })
local UserCode          = (require "st.zwave.CommandClass.UserCode")({ version = 1 })
local Alarm             = (require "st.zwave.CommandClass.Alarm")({ version = 1 })
local access_control_event = Notification.event.access_control

test.disable_startup_messages()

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
  profile = t_utils.get_profile_definition("base-lock.yml"),
  zwave_endpoints = zwave_lock_endpoints,
})
local mock_latest_state = {}
local function mock_state_key(component_id, capability_id, attribute_name)
  return table.concat({ component_id, capability_id, attribute_name }, "|")
end

local function install_state_mocks()
  mock_latest_state = {}
  -- tables.lua calls device.log.* unconditionally and get_state guards on
  -- supports_capability; stub both for the pre-init seeding phase.
  rawset(mock_device, "log", {
    debug = function() end, info = function() end, warn = function() end, error = function() end,
  })
  rawset(mock_device, "supports_capability", function(_, capability)
    local id = type(capability) == "table" and capability.ID or capability
    return id == capabilities.lockUsers.ID or id == capabilities.lockCredentials.ID
  end)
  mock_device.get_latest_state = function(_, component_id, capability_id, attribute_name, default_value)
    local value = mock_latest_state[mock_state_key(component_id, capability_id, attribute_name)]
    if value == nil then
      if capability_id == capabilities.lockCredentials.ID and attribute_name == capabilities.lockCredentials.credentials.NAME then
        value = mock_device.persistent_store.persistedCredentials
      elseif capability_id == capabilities.lockUsers.ID and attribute_name == capabilities.lockUsers.users.NAME then
        value = mock_device.persistent_store.persistedUsers
      end
    end
    if value == nil then return default_value end
    return value
  end
  local original_set_field = mock_device.set_field
  mock_device.set_field = function(_, key, value, opts)
    if opts and opts.persist then
      mock_device.persistent_store[key] = value
    else
      mock_device.transient_store[key] = value
    end
    if original_set_field then original_set_field(mock_device, key, value, opts) end
  end
  mock_device.emit_event = function(_, event)
    mock_latest_state[mock_state_key("main", event.capability.ID, event.attribute.NAME)] = event.value.value
    local message = mock_device:generate_test_message("main", event)
    test.socket.capability:send(message[1], json.encode(message[2]))
  end
end

-- ── helpers ────────────────────────────────────────────────────────────────

local function test_init()
  mock_device.persistent_store = {}
  mock_device.transient_store = {}
  install_state_mocks()
  mock_device:set_field(constants.DRIVER_STATE.SLGA_MIGRATED, true, { persist = true })
  test.mock_device.add_test_device(mock_device)
end
test.set_test_init_function(test_init)

local function expect_set_pin_code(user_identifier, user_code)
  test.socket.zwave:__expect_send(
    UserCode:Set({
      user_identifier = user_identifier,
      user_code = user_code,
      user_id_status = UserCode.user_id_status.ENABLED_GRANT_ACCESS,
    }):build_test_tx(mock_device.id)
  )
end

local function expect_clear_pin_code(user_identifier)
  test.socket.zwave:__expect_send(
    UserCode:Set({
      user_identifier = user_identifier,
      user_id_status = UserCode.user_id_status.AVAILABLE,
    }):build_test_tx(mock_device.id)
  )
end

local function queue_user_code_added(user_identifier)
  test.socket.zwave:__queue_receive({ mock_device.id, Notification:Report({
    notification_type = Notification.notification_type.ACCESS_CONTROL,
    event = access_control_event.NEW_USER_CODE_ADDED,
    event_parameter = string.char(user_identifier),
  }) })
end

-- Seed through table_utils.add_entry: it calls set_field(..., {persist = true}),
-- which is copied to the real driver device when it is lazily created. Writing
-- only to mock_latest_state / persistent_store never reaches the driver.
local function seed_entries(table_name, capability_attr, key_name, entries)
  for i, entry in ipairs(entries) do
    local so_far = {}
    for j = 1, i do table.insert(so_far, entries[j]) end
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capability_attr(so_far, { visibility = { displayed = false } })))
    assert(table_utils.add_entry(mock_device, table_name, entry) == constants.COMMAND_RESULT.SUCCESS,
      "seed " .. table_name .. ": add_entry failed for " .. key_name .. "=" .. tostring(entry[key_name]))
  end
  test.wait_for_events()
end

local function seed_users(entries)
  seed_entries("users", capabilities.lockUsers.users, "userIndex", entries)
end

local function seed_credentials(entries)
  seed_entries("credentials", capabilities.lockCredentials.credentials, "credentialIndex", entries)
end

-- ============================================================================
-- addCredential
-- ============================================================================

test.register_coroutine_test(
  "addCredential: sends SetPINCode to the lock and emits success when the lock acknowledges",
  function()
    -- Queue the capability command: userIndex=0 (new user), userType="guest", credentialType="pin", credentialData="1234"
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "addCredential",
        args = { 0, "guest", "pin", "1234" } },
    })

    -- Expect SetPINCode to be sent to the lock
    expect_set_pin_code(1, "1234")
    test.wait_for_events()

    -- Lock responds with SUCCESS
    queue_user_code_added(1)

    -- Handler adds the credential, then a new user, to the tables.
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
    -- commandResult with userIndex and credentialIndex
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "addCredential", statusCode = "success", userIndex = 1, credentialIndex = 1 },
          { state_change = true, visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "addCredential: emits duplicate when the lock returns DUPLICATE_CODE",
  function()
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "addCredential",
        args = { 0, "guest", "pin", "1234" } },
    })

    expect_set_pin_code(1, "1234")
    test.wait_for_events()

    test.socket.zwave:__queue_receive({ mock_device.id, Notification:Report({ notification_type = Notification.notification_type.ACCESS_CONTROL, event = access_control_event.NEW_USER_CODE_NOT_ADDED_DUE_TO_DUPLICATE_CODE, event_parameter = string.char(1) }) })

    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "addCredential", statusCode = "duplicate" },
          { state_change = true, visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "addCredential: returns busy when another operation is already in progress",
  function()
    -- Put the device into busy state by starting an addCredential operation
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "addCredential",
        args = { 0, "guest", "pin", "1234" } },
    })
    expect_set_pin_code(1, "1234")
    test.wait_for_events()

    -- Second addCredential while first is still pending → should get busy
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "addCredential",
        args = { 0, "guest", "pin", "5678" } },
    })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "addCredential", statusCode = "busy" },
          { state_change = true, visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

-- ============================================================================
-- updateCredential
-- ============================================================================

test.register_coroutine_test(
  "updateCredential: returns failure when cached credential state is unavailable",
  function()
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "updateCredential",
        args = { 1, 1, "pin", "newPin9" } },
    })

    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "updateCredential", statusCode = "failure" },
          { state_change = true, visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "updateCredential: returns failure immediately when the credential does not exist in the table",
  function()
    -- No credentials seeded — credentialIndex 99 does not exist
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "updateCredential",
        args = { 99, 99, "pin", "badPin" } },
    })

    -- No z-wave message should be sent
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "updateCredential", statusCode = "failure" },
          { state_change = true, visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "updateCredential: returns busy when another operation is already in progress",
  function()
    mock_device:set_field(operations.PENDING_OPERATION, { command = constants.LOCK_CREDENTIALS.ADD, args = {}, busy_since = os.time(), token = 0 }, {})

    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "updateCredential",
        args = { 1, 1, "pin", "pin2222" } },
    })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "updateCredential", statusCode = "busy" },
          { state_change = true, visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "addCredential: names the new user and credential after credentialName when one is given",
  function()
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "addCredential",
        args = { 0, "guest", "pin", "1234", "Front Door" } },
    })
    expect_set_pin_code(1, "1234")
    test.wait_for_events()

    queue_user_code_added(1)
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.credentials(
          { { userIndex = 1, credentialIndex = 1, credentialType = "pin", credentialName = "Front Door" } },
          { visibility = { displayed = false } }
        ))
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockUsers.users(
          { { userIndex = 1, userName = "Front Door", userType = "guest" } },
          { visibility = { displayed = false } }
        ))
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "addCredential", statusCode = "success", userIndex = 1, credentialIndex = 1 },
          { state_change = true, visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "addCredential: attaches the next free credential slot to an existing user without a credential when userIndex is non-zero",
  function()
    seed_users({
      { userIndex = 1, userName = "Alice", userType = "guest" },
      { userIndex = 2, userName = "Bob",   userType = "guest" },
    })
    seed_credentials({ { userIndex = 1, credentialIndex = 1, credentialType = "pin" } })

    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "addCredential",
        args = { 2, "guest", "pin", "5678" } },
    })
    -- slot 1 is taken, so the next available credential slot, 2, is used
    expect_set_pin_code(2, "5678")
    test.wait_for_events()

    queue_user_code_added(2)
    -- the credential is attached to the existing user 2; no user is added
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.credentials(
          {
            { userIndex = 1, credentialIndex = 1, credentialType = "pin" },
            { userIndex = 2, credentialIndex = 2, credentialType = "pin", credentialName = "Guest 2" },
          },
          { visibility = { displayed = false } }
        ))
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "addCredential", statusCode = "success", userIndex = 2, credentialIndex = 2 },
          { state_change = true, visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "addCredential: fails without contacting the lock when the user already has a credential",
  function()
    seed_users({ { userIndex = 1, userName = "Alice", userType = "guest" } })
    seed_credentials({ { userIndex = 1, credentialIndex = 1, credentialType = "pin" } })

    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "addCredential",
        args = { 1, "guest", "pin", "5678" } },
    })
    -- No Z-Wave message should be sent
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "addCredential", statusCode = "invalidCommand" },
          { state_change = true, visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "addCredential: fails without contacting the lock when userIndex does not map to an existing user",
  function()
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "addCredential",
        args = { 5, "guest", "pin", "1234" } },
    })
    -- No Z-Wave message should be sent
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "addCredential", statusCode = "invalidCommand" },
          { state_change = true, visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "updateCredential: rejects the command when userIndex is not the credential's current user",
  function()
    seed_credentials({ { userIndex = 1, credentialIndex = 1, credentialType = "pin" } })

    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "updateCredential",
        args = { 2, 1, "pin", "newPin9" } },
    })
    -- No Z-Wave message should be sent
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "updateCredential", statusCode = "invalidCommand" },
          { state_change = true, visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "updateCredential: applies a changed credentialName to the credentials table",
  function()
    seed_users({ { userIndex = 1, userName = "Alice", userType = "guest" } })
    seed_credentials({ { userIndex = 1, credentialIndex = 1, credentialType = "pin", credentialName = "Old" } })

    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "updateCredential",
        args = { 1, 1, "pin", "newPin9", "New" } },
    })
    expect_set_pin_code(1, "newPin9")
    test.wait_for_events()

    queue_user_code_added(1)
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.credentials(
          { { userIndex = 1, credentialIndex = 1, credentialType = "pin", credentialName = "New" } },
          { visibility = { displayed = false } }
        ))
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "updateCredential", statusCode = "success", userIndex = 1, credentialIndex = 1 },
          { state_change = true, visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

-- ============================================================================
-- deleteCredential
-- ============================================================================

test.register_coroutine_test(
  "deleteCredential: returns failure when credential state is unavailable",
  function()
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "deleteCredential",
        args = { 1, "pin" } },
    })

    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "deleteCredential", statusCode = "failure" },
          { state_change = true, visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "deleteCredential: returns failure when credential state is unavailable",
  function()
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "deleteCredential",
        args = { 1, "pin" } },
    })

    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "deleteCredential", statusCode = "failure" },
          { state_change = true, visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "deleteCredential: removes a credential whose userIndex maps to no user",
  function()
    -- seed via the persistent store, which the driver falls back to when the capability state cache is empty
    mock_device:set_field("persistedCredentials",
      { { userIndex = 7, credentialIndex = 1, credentialType = "pin" } }, { persist = true })

    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "deleteCredential",
        args = { 1, "pin" } },
    })
    test.socket.zwave:__expect_send(
      UserCode:Set({ user_identifier = 1, user_id_status = UserCode.user_id_status.AVAILABLE }):build_test_tx(mock_device.id)
    )
    test.wait_for_events()

    test.socket.zwave:__queue_receive({
      mock_device.id,
      UserCode:Report({ user_identifier = 1, user_id_status = UserCode.user_id_status.AVAILABLE }),
    })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.credentials({}, { visibility = { displayed = false } }))
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "deleteCredential", statusCode = "success", credentialIndex = 1, userIndex = 7 },
          { state_change = true, visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "deleteCredential: removes a credential whose credentialIndex maps to no credential",
  function()
    -- the credential exists in state, but the lock has nothing stored in that slot.
    -- seed via the persistent store, which the driver falls back to when the capability state cache is empty
    mock_device:set_field("persistedUsers",
      { { userIndex = 3, userName = "Alice", userType = "guest" } }, { persist = true })
    mock_device:set_field("persistedCredentials",
      { { userIndex = 3, credentialIndex = 3, credentialType = "pin" } }, { persist = true })

    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "deleteCredential",
        args = { 3, "pin" } },
    })
    test.socket.zwave:__expect_send(
      UserCode:Set({ user_identifier = 3, user_id_status = UserCode.user_id_status.AVAILABLE }):build_test_tx(mock_device.id)
    )
    test.wait_for_events()

    -- the lock reports the slot as available, so the stale credential entry should be removed (the user is kept)
    test.socket.zwave:__queue_receive({
      mock_device.id,
      UserCode:Report({ user_identifier = 3, user_id_status = UserCode.user_id_status.AVAILABLE }),
    })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.credentials({}, { visibility = { displayed = false } }))
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "deleteCredential", statusCode = "success", credentialIndex = 3, userIndex = 3 },
          { state_change = true, visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "deleteCredential: returns failure immediately when the credentialIndex does not exist in the table",
  function()
    -- No credentials seeded — index 5 is unknown
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "deleteCredential",
        args = { 5, "pin" } },
    })

    -- No z-wave messages should be sent
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "deleteCredential", statusCode = "failure" },
          { state_change = true, visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "deleteCredential: returns busy when another operation is already in progress",
  function()
    mock_device:set_field(operations.PENDING_OPERATION, { command = constants.LOCK_CREDENTIALS.ADD, args = {}, busy_since = os.time(), token = 0 }, {})

    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "deleteCredential",
        args = { 1, "pin" } },
    })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "deleteCredential", statusCode = "busy" },
          { state_change = true, visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

-- ============================================================================
-- deleteAllCredentials
-- ============================================================================

test.register_coroutine_test(
  "deleteAllCredentials: sends a single UserCode Set for identifier 0 and emits success on notification",
  function()
    seed_users({
      { userIndex = 1, userName = "Alice", userType = "guest" },
    })
    seed_credentials({
      { userIndex = 1, credentialIndex = 1, credentialType = "pin" },
    })

    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "deleteAllCredentials", args = {} },
    })
    expect_clear_pin_code(0)
    test.wait_for_events()

    -- the lock confirms the clear with its notification, which completes the operation
    test.socket.zwave:__queue_receive({ mock_device.id, Notification:Report({
      notification_type = Notification.notification_type.ACCESS_CONTROL,
      event = Notification.event.access_control.ALL_USER_CODES_DELETED,
    }) })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.credentials({}, { visibility = { displayed = false } }))
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "deleteAllCredentials", statusCode = "success" },
          { state_change = true, visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "deleteAllCredentials: emits busy when another operation is already in progress",
  function()
    mock_device:set_field(operations.PENDING_OPERATION, { command = constants.LOCK_CREDENTIALS.ADD, args = {}, busy_since = os.time(), token = 0 }, {})

    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "deleteAllCredentials", args = {} },
    })

    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "deleteAllCredentials", statusCode = "busy" },
          { state_change = true, visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "deleteAllCredentials: returns busy when another operation is already in progress",
  function()
    -- a recorded credential gives the first deleteAllCredentials something to read back, so it stays pending
    seed_users({ { userIndex = 1, userName = "Alice", userType = "guest" } })
    seed_credentials({ { userIndex = 1, credentialIndex = 1, credentialType = "pin" } })

    -- First deleteAllCredentials starts the z-wave flow (device is now busy)
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "deleteAllCredentials", args = {} },
    })
    -- deleteAllCredentials sends a single UserCode:Set (identifier 0) AVAILABLE command
    expect_clear_pin_code(0)
    test.wait_for_events()

    -- Second deleteAllCredentials while first is pending → busy
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "deleteAllCredentials", args = {} },
    })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "deleteAllCredentials", statusCode = "busy" },
          { state_change = true, visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "deleteCredential: rejects credentialIndex 0 with invalidCommand and sends no z-wave command",
  function()
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "deleteCredential",
        args = { 0, "pin" } },
    })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "deleteCredential", statusCode = "invalidCommand" },
          { state_change = true, visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "updateCredential: rejects credentialIndex 0 with invalidCommand and sends no z-wave command",
  function()
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "updateCredential",
        args = { 1, 0, "pin", "1234" } },
    })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "updateCredential", statusCode = "invalidCommand" },
          { state_change = true, visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

-- ============================================================================
-- confirmation of a credential set that the lock does not confirm with a notification
-- ============================================================================

local function queue_add_credential_and_expect_set()
  test.timer.__create_and_queue_test_time_advance_timer(operations.BUSY_TIMEOUT, "oneshot")
  test.socket.capability:__queue_receive({
    mock_device.id,
    { capability = capabilities.lockCredentials.ID, command = "addCredential",
      args = { 0, "guest", "pin", "1234" } },
  })
  expect_set_pin_code(1, "1234")
  test.wait_for_events()
end

-- Advance to the end of the confirmation wait. The read-back wait is only created then, so its test timer must be
-- queued just before, or it would count its time from now.
local function advance_to_read_back()
  test.mock_time.advance_time(operations.BUSY_TIMEOUT - 1)
  test.timer.__create_and_queue_test_time_advance_timer(operations.PROBE_TIMEOUT, "oneshot")
  test.mock_time.advance_time(1)
end

local function expect_add_credential_success()
  test.socket.capability:__expect_send(
    mock_device:generate_test_message("main",
      capabilities.lockCredentials.credentials(
        { { userIndex = 1, credentialIndex = 1, credentialType = "pin", credentialName = "Guest 1" } },
        { visibility = { displayed = false } })))
  test.socket.capability:__expect_send(
    mock_device:generate_test_message("main",
      capabilities.lockUsers.users(
        { { userIndex = 1, userName = "Guest 1", userType = "guest" } },
        { visibility = { displayed = false } })))
  test.socket.capability:__expect_send(
    mock_device:generate_test_message("main",
      capabilities.lockCredentials.commandResult(
        { commandName = "addCredential", statusCode = "success", userIndex = 1, credentialIndex = 1 },
        { state_change = true, visibility = { displayed = false } })))
end

local function occupied_slot_report()
  return UserCode:Report({
    user_identifier = 1,
    user_id_status = UserCode.user_id_status.ENABLED_GRANT_ACCESS,
    user_code = "1234",
  })
end

test.register_coroutine_test(
  "addCredential: when the notification arrives, no read-back is sent and the result is emitted once",
  function()
    queue_add_credential_and_expect_set()
    queue_user_code_added(1)
    expect_add_credential_success()
    test.wait_for_events()

    -- neither wait does anything after the command ended
    test.mock_time.advance_time(operations.BUSY_TIMEOUT)
    test.mock_time.advance_time(operations.PROBE_TIMEOUT)
    test.wait_for_events()
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "addCredential: when the notification is lost, the read-back report confirms the credential",
  function()
    queue_add_credential_and_expect_set()

    advance_to_read_back()
    test.socket.zwave:__expect_send(UserCode:Get({ user_identifier = 1 }):build_test_tx(mock_device.id))
    test.wait_for_events()

    test.socket.zwave:__queue_receive({ mock_device.id, occupied_slot_report() })
    expect_add_credential_success()
    test.wait_for_events()

    -- the read-back wait does not fail a command that was confirmed
    test.mock_time.advance_time(operations.PROBE_TIMEOUT)
    test.wait_for_events()
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "addCredential: a read-back report arriving after the notification does not emit a second result",
  function()
    queue_add_credential_and_expect_set()
    queue_user_code_added(1)
    expect_add_credential_success()
    test.wait_for_events()

    test.socket.zwave:__queue_receive({ mock_device.id, occupied_slot_report() })
    test.wait_for_events()
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "addCredential: ends without a result when neither the notification nor the probe answer arrives",
  function()
    queue_add_credential_and_expect_set()

    advance_to_read_back()
    test.socket.zwave:__expect_send(UserCode:Get({ user_identifier = 1 }):build_test_tx(mock_device.id))
    test.wait_for_events()

    -- no answer is not a failure: nothing is emitted, and the operation is cleared
    test.mock_time.advance_time(operations.PROBE_TIMEOUT)
    test.wait_for_events()
    assert(mock_device:get_field(operations.PENDING_OPERATION) == nil)
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "updateCredential: ends without a result when the lock never confirms the update",
  function()
    seed_users({ { userIndex = 1, userName = "Alice", userType = "guest" } })
    seed_credentials({ { userIndex = 1, credentialIndex = 1, credentialType = "pin", credentialName = "Alice" } })

    test.timer.__create_and_queue_test_time_advance_timer(operations.BUSY_TIMEOUT, "oneshot")
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "updateCredential",
        args = { 1, 1, "pin", "5678" } },
    })
    expect_set_pin_code(1, "5678")
    test.wait_for_events()

    advance_to_read_back()
    test.socket.zwave:__expect_send(UserCode:Get({ user_identifier = 1 }):build_test_tx(mock_device.id))
    test.wait_for_events()

    test.mock_time.advance_time(operations.PROBE_TIMEOUT)
    test.wait_for_events()
    assert(mock_device:get_field(operations.PENDING_OPERATION) == nil)
  end,
  { min_api_version = 15 }
)

-- ============================================================================
-- confirmation of a deleteCredential that the lock does not confirm with a notification
-- ============================================================================

local function queue_delete_credential_and_expect_set()
  seed_users({ { userIndex = 1, userName = "Alice", userType = "guest" } })
  seed_credentials({ { userIndex = 1, credentialIndex = 1, credentialType = "pin", credentialName = "Alice" } })

  test.timer.__create_and_queue_test_time_advance_timer(operations.BUSY_TIMEOUT, "oneshot")
  test.socket.capability:__queue_receive({
    mock_device.id,
    { capability = capabilities.lockCredentials.ID, command = "deleteCredential", args = { 1, "pin" } },
  })
  test.socket.zwave:__expect_send(
    UserCode:Set({ user_identifier = 1, user_id_status = UserCode.user_id_status.AVAILABLE }):build_test_tx(mock_device.id)
  )
  test.wait_for_events()
end

test.register_coroutine_test(
  "deleteCredential: when neither the notification nor the probe answer arrives, ends without a result and keeps the credential",
  function()
    queue_delete_credential_and_expect_set()

    advance_to_read_back()
    test.socket.zwave:__expect_send(UserCode:Get({ user_identifier = 1 }):build_test_tx(mock_device.id))
    test.wait_for_events()

    test.mock_time.advance_time(operations.PROBE_TIMEOUT)
    test.wait_for_events()
    assert(mock_device:get_field(operations.PENDING_OPERATION) == nil)

    -- the unconfirmed delete leaves the credential in the table, so it can be deleted again
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "deleteCredential", args = { 1, "pin" } },
    })
    test.socket.zwave:__expect_send(
      UserCode:Set({ user_identifier = 1, user_id_status = UserCode.user_id_status.AVAILABLE }):build_test_tx(mock_device.id)
    )
    test.wait_for_events()
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "deleteCredential: when the notification is lost, the read-back report confirms the delete",
  function()
    queue_delete_credential_and_expect_set()

    advance_to_read_back()
    test.socket.zwave:__expect_send(UserCode:Get({ user_identifier = 1 }):build_test_tx(mock_device.id))
    test.wait_for_events()

    test.socket.zwave:__queue_receive({
      mock_device.id,
      UserCode:Report({ user_identifier = 1, user_id_status = UserCode.user_id_status.AVAILABLE }),
    })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.credentials({}, { visibility = { displayed = false } }))
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "deleteCredential", statusCode = "success", credentialIndex = 1, userIndex = 1 },
          { state_change = true, visibility = { displayed = false } }
        ))
    )
    test.wait_for_events()

    -- the read-back wait does not fail a delete that was confirmed
    test.mock_time.advance_time(operations.PROBE_TIMEOUT)
    test.wait_for_events()
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "addCredential: a stale operation is cleared without a result, and the new command proceeds",
  function()
    -- an add whose confirmation never came, started longer ago than BUSY_TIMEOUT
    mock_device:set_field(operations.PENDING_OPERATION,
      { command = constants.LOCK_CREDENTIALS.ADD, args = {}, busy_since = os.time() - 60, token = 0 }, {})

    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "addCredential",
        args = { 0, "guest", "pin", "1234" } },
    })
    -- no result is emitted for the stale add: only the new add's Set is sent
    expect_set_pin_code(1, "1234")
    test.wait_for_events()
  end,
  { min_api_version = 15 }
)

-- ============================================================================
-- confirmation of a deleteAllCredentials that the lock does not confirm with a notification
-- ============================================================================

test.register_coroutine_test(
  "deleteAllCredentials: ends without a result and keeps the credentials when the sentinel probe gets no answer",
  function()
    seed_users({ { userIndex = 1, userName = "Alice", userType = "guest" } })
    seed_credentials({ { userIndex = 1, credentialIndex = 1, credentialType = "pin" } })

    test.timer.__create_and_queue_test_time_advance_timer(operations.BUSY_TIMEOUT, "oneshot")
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "deleteAllCredentials", args = {} },
    })
    expect_clear_pin_code(0)
    test.wait_for_events()

    advance_to_read_back()
    test.socket.zwave:__expect_send(UserCode:Get({ user_identifier = 1 }):build_test_tx(mock_device.id))
    test.wait_for_events()

    test.mock_time.advance_time(operations.PROBE_TIMEOUT)
    test.wait_for_events()
    assert(mock_device:get_field(operations.PENDING_OPERATION) == nil)
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "deleteAllCredentials: succeeds without a read-back when no credential is recorded",
  function()
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "deleteAllCredentials", args = {} },
    })
    expect_clear_pin_code(0)
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "deleteAllCredentials", statusCode = "success" },
          { state_change = true, visibility = { displayed = false } })))
    test.wait_for_events()
  end,
  { min_api_version = 15 }
)

-- ============================================================================
-- a probe answer that contradicts the operation fails it
-- ============================================================================

local function expect_failure(command_name)
  test.socket.capability:__expect_send(
    mock_device:generate_test_message("main",
      capabilities.lockCredentials.commandResult(
        { commandName = command_name, statusCode = "failure" },
        { state_change = true, visibility = { displayed = false } })))
end

local function empty_slot_report(user_identifier)
  return UserCode:Report({ user_identifier = user_identifier, user_id_status = UserCode.user_id_status.AVAILABLE })
end

test.register_coroutine_test(
  "addCredential: fails when the probe shows the slot empty",
  function()
    queue_add_credential_and_expect_set()

    advance_to_read_back()
    test.socket.zwave:__expect_send(UserCode:Get({ user_identifier = 1 }):build_test_tx(mock_device.id))
    test.wait_for_events()

    test.socket.zwave:__queue_receive({ mock_device.id, empty_slot_report(1) })
    expect_failure("addCredential")
    test.wait_for_events()
    assert(mock_device:get_field(operations.PENDING_OPERATION) == nil)
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "addCredential: a report that another slot is empty does not fail the add",
  function()
    queue_add_credential_and_expect_set()

    -- slot 5 is not the slot being added, so this says nothing about the add
    test.socket.zwave:__queue_receive({ mock_device.id, empty_slot_report(5) })
    test.wait_for_events()

    queue_user_code_added(1)
    expect_add_credential_success()
    test.wait_for_events()
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "updateCredential: fails and drops the credential when the probe shows the slot empty",
  function()
    seed_users({ { userIndex = 1, userName = "Alice", userType = "guest" } })
    seed_credentials({ { userIndex = 1, credentialIndex = 1, credentialType = "pin", credentialName = "Alice" } })

    test.timer.__create_and_queue_test_time_advance_timer(operations.BUSY_TIMEOUT, "oneshot")
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "updateCredential",
        args = { 1, 1, "pin", "5678" } },
    })
    expect_set_pin_code(1, "5678")
    test.wait_for_events()

    advance_to_read_back()
    test.socket.zwave:__expect_send(UserCode:Get({ user_identifier = 1 }):build_test_tx(mock_device.id))
    test.wait_for_events()

    -- the code is gone from the lock, so the tables drop it, and the update fails
    test.socket.zwave:__queue_receive({ mock_device.id, empty_slot_report(1) })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.credentials({}, { visibility = { displayed = false } })))
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockUsers.users({}, { visibility = { displayed = false } })))
    expect_failure("updateCredential")
    test.wait_for_events()
    assert(mock_device:get_field(operations.PENDING_OPERATION) == nil)
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "deleteCredential: fails and keeps the credential when the probe shows the slot still occupied",
  function()
    queue_delete_credential_and_expect_set()

    advance_to_read_back()
    test.socket.zwave:__expect_send(UserCode:Get({ user_identifier = 1 }):build_test_tx(mock_device.id))
    test.wait_for_events()

    test.socket.zwave:__queue_receive({ mock_device.id, occupied_slot_report() })
    expect_failure("deleteCredential")
    test.wait_for_events()
    assert(mock_device:get_field(operations.PENDING_OPERATION) == nil)
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "deleteAllCredentials: fails and keeps the credentials when the sentinel probe shows its slot still occupied",
  function()
    seed_users({ { userIndex = 1, userName = "Alice", userType = "guest" } })
    seed_credentials({ { userIndex = 1, credentialIndex = 1, credentialType = "pin" } })

    test.timer.__create_and_queue_test_time_advance_timer(operations.BUSY_TIMEOUT, "oneshot")
    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "deleteAllCredentials", args = {} },
    })
    expect_clear_pin_code(0)
    test.wait_for_events()

    advance_to_read_back()
    test.socket.zwave:__expect_send(UserCode:Get({ user_identifier = 1 }):build_test_tx(mock_device.id))
    test.wait_for_events()

    test.socket.zwave:__queue_receive({ mock_device.id, occupied_slot_report() })
    expect_failure("deleteAllCredentials")
    test.wait_for_events()
    assert(mock_device:get_field(operations.PENDING_OPERATION) == nil)
  end,
  { min_api_version = 15 }
)

-- ============================================================================
-- a report settles the pending operation only if it is about the operation's slot
-- ============================================================================

test.register_coroutine_test(
  "addCredential: an occupied report for another slot is recorded as a lock change and does not confirm the add",
  function()
    queue_add_credential_and_expect_set()

    test.socket.zwave:__queue_receive({ mock_device.id, UserCode:Report({
      user_identifier = 5,
      user_id_status = UserCode.user_id_status.ENABLED_GRANT_ACCESS,
      user_code = "9999",
    }) })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.credentials(
          { { userIndex = 1, credentialIndex = 5, credentialType = "pin", credentialName = "Guest 1" } },
          { visibility = { displayed = false } })))
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockUsers.users(
          { { userIndex = 1, userName = "Guest 1", userType = "guest" } },
          { visibility = { displayed = false } })))
    test.wait_for_events()

    -- the add is still pending: its own slot confirms it, for a new user
    queue_user_code_added(1)
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.credentials({
          { userIndex = 1, credentialIndex = 5, credentialType = "pin", credentialName = "Guest 1" },
          { userIndex = 2, credentialIndex = 1, credentialType = "pin", credentialName = "Guest 2" },
        }, { visibility = { displayed = false } })))
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockUsers.users({
          { userIndex = 1, userName = "Guest 1", userType = "guest" },
          { userIndex = 2, userName = "Guest 2", userType = "guest" },
        }, { visibility = { displayed = false } })))
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "addCredential", statusCode = "success", userIndex = 2, credentialIndex = 1 },
          { state_change = true, visibility = { displayed = false } })))
    test.wait_for_events()
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "deleteCredential: is busy while a deleteUser is pending, and sends nothing",
  function()
    seed_users({ { userIndex = 1, userName = "Alice", userType = "guest" } })
    seed_credentials({ { userIndex = 1, credentialIndex = 1, credentialType = "pin", credentialName = "Alice" } })

    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockUsers.ID, command = "deleteUser", args = { 1 } },
    })
    expect_clear_pin_code(1)
    test.wait_for_events()

    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "deleteCredential", args = { 1, "pin" } },
    })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "deleteCredential", statusCode = "busy" },
          { state_change = true, visibility = { displayed = false } })))
    test.wait_for_events()
  end,
  { min_api_version = 15 }
)

test.register_coroutine_test(
  "deleteAllCredentials: an Alarm v1 all codes deleted report confirms the clear at once",
  function()
    seed_users({ { userIndex = 1, userName = "Alice", userType = "guest" } })
    seed_credentials({ { userIndex = 1, credentialIndex = 1, credentialType = "pin" } })

    test.socket.capability:__queue_receive({
      mock_device.id,
      { capability = capabilities.lockCredentials.ID, command = "deleteAllCredentials", args = {} },
    })
    expect_clear_pin_code(0)
    test.wait_for_events()

    test.socket.zwave:__queue_receive({ mock_device.id, Alarm:Report({ alarm_type = 32 }) })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.credentials({}, { visibility = { displayed = false } })))
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lockCredentials.commandResult(
          { commandName = "deleteAllCredentials", statusCode = "success" },
          { state_change = true, visibility = { displayed = false } })))
    test.wait_for_events()
    assert(mock_device:get_field(operations.PENDING_OPERATION) == nil)
  end,
  { min_api_version = 15 }
)

test.run_registered_tests()
