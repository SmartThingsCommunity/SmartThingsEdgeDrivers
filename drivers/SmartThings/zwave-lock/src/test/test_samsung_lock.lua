-- Copyright 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

local test = require "integration_test"
local capabilities = require "st.capabilities"
local zw_test_utils = require "integration_test.zwave_test_utils"
local t_utils = require "integration_test.utils"
local UserCode = (require "st.zwave.CommandClass.UserCode")({version=1})
local DoorLock = (require "st.zwave.CommandClass.DoorLock")({version=1})
local Battery = (require "st.zwave.CommandClass.Battery")({version=1})
local Notification = (require "st.zwave.CommandClass.Notification")({version=3})
local lock_utils = require "lock_utils.constants".DRIVER_STATE

test.disable_startup_messages()

local SAMSUNG_MANUFACTURER_ID = 0x022E
local SAMSUNG_PRODUCT_TYPE = 0x0001
local SAMSUNG_PRODUCT_ID = 0x0001

local mock_device = test.mock_device.build_test_zwave_device(
  {
    profile = t_utils.get_profile_definition("base-lock.yml"),
    _provisioning_state = "TYPED",
    zwave_manufacturer_id = SAMSUNG_MANUFACTURER_ID,
    zwave_product_type = SAMSUNG_PRODUCT_TYPE,
    zwave_product_id = SAMSUNG_PRODUCT_ID,
  }
)

local function test_init()
  test.mock_device.add_test_device(mock_device)
end

test.set_test_init_function(test_init)

local function added()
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
  assert(mock_device:get_field(lock_utils.SLGA_MIGRATED) == true, "Device should be marked as migrated")
end

test.register_coroutine_test(
  "When the device is added an unlocked event should be sent",
  function()
    added()
    test.socket.device_lifecycle:__queue_receive({ mock_device.id, "doConfigure" })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.lock.lock.unlocked())
    )
    mock_device:expect_metadata_update({ provisioning_state = "PROVISIONED" })
  end
)

test.register_coroutine_test(
  "Setting a user code name should be handled",
  function()
    added()
    test.socket.capability:__queue_receive({ mock_device.id, { capability = capabilities.lockCredentials.ID, command = "addCredential", args = { 0, "guest", "pin", "1234"} } })
    test.socket.zwave:__expect_send(
      zw_test_utils.zwave_test_build_send_command(
        mock_device,
        UserCode:Set({user_identifier = 1, user_code = "1234", user_id_status = UserCode.user_id_status.ENABLED_GRANT_ACCESS})
      )
    )
    test.wait_for_events()
    test.socket.zwave:__queue_receive({
      mock_device.id,
      Notification:Report({
        notification_type = Notification.notification_type.ACCESS_CONTROL,
        event = Notification.event.access_control.NEW_USER_CODE_ADDED,
        event_parameter = "" }
      )
    })
    test.socket.zwave:__expect_send(
      zw_test_utils.zwave_test_build_send_command(
        mock_device,
        UserCode:Get({user_identifier = 1})
      )
    )
    test.socket.zwave:__queue_receive({
      mock_device.id,
      UserCode:Report({
        user_identifier = 1,
        user_code = "1234",
        user_id_status = UserCode.user_id_status.ENABLED_GRANT_ACCESS
      })
    })
    test.socket.capability:__set_channel_ordering("relaxed")
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main",
        capabilities.lockCredentials.credentials({{ userIndex = 1, credentialIndex = 1, credentialType = "pin", credentialName = "Guest 1" }},
        { visibility = { displayed = false } })
      )
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main",
        capabilities.lockUsers.users({{ userIndex = 1, userName = "Guest 1", userType = "guest" }},
        { visibility = { displayed = false } })
      )
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main",
        capabilities.lockCredentials.commandResult(
          { commandName = "addCredential", statusCode = "success", credentialIndex = 1, userIndex = 1},
          { state_change = true, visibility = { displayed = false } }
        )
      )
    )
  end
)

test.register_coroutine_test(
  "Notification about correctly added code should be handled",
  function()
    added()
    test.socket.capability:__queue_receive({ mock_device.id, { capability = capabilities.lockCredentials.ID, command = "addCredential", args = { 0, "guest", "pin", "1234"} } })
    test.socket.zwave:__expect_send(
      zw_test_utils.zwave_test_build_send_command(
        mock_device,
        UserCode:Set({user_identifier = 1, user_code = "1234", user_id_status = UserCode.user_id_status.ENABLED_GRANT_ACCESS})
      )
    )
    test.wait_for_events()
    test.socket.zwave:__queue_receive({ mock_device.id,
      Notification:Report({
        notification_type = Notification.notification_type.ACCESS_CONTROL,
        event = Notification.event.access_control.NEW_USER_CODE_ADDED,
        event_parameter = string.char(1)
      })
    })
    test.socket.zwave:__expect_send(
      zw_test_utils.zwave_test_build_send_command(
        mock_device,
        UserCode:Get({user_identifier = 1})
      )
    )
  end
)

test.register_coroutine_test(
  "All user codes should be reported as deleted upon changing Master Code",
  function()
    added()
    mock_device:set_field("persistedUsers", {
      { userIndex = 1, userName = "Code 1", userType = "guest" },
      { userIndex = 2, userName = "Code 2", userType = "guest" },
      { userIndex = 3, userName = "Code 3", userType = "guest" },
    }, { persist = true })
    mock_device:set_field("persistedCredentials", {
      { userIndex = 1, credentialIndex = 1, credentialType = "pin" },
      { userIndex = 2, credentialIndex = 2, credentialType = "pin" },
      { userIndex = 3, credentialIndex = 3, credentialType = "pin" },
    }, { persist = true })
    test.socket.capability:__queue_receive({
      mock_device.id,
      {
        capability = capabilities.lockUsers.ID,
        command = "updateUser",
        args = {1, "new name", "guest" }
      },
    })
    test.socket.capability:__set_channel_ordering("relaxed")
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main",
        capabilities.lockUsers.commandResult(
          { commandName = "updateUser", statusCode = "success", userIndex = 1 },
          { state_change = true, visibility = { displayed = false } }
        )
      )
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main",
        capabilities.lockUsers.users({
          { userIndex = 1, userName = "new name", userType = "guest" },
          { userIndex = 2, userName = "Code 2", userType = "guest" },
          { userIndex = 3, userName = "Code 3", userType = "guest" }
        },
        { visibility = { displayed = false } })
      )
    )
    test.wait_for_events()
    test.socket.zwave:__queue_receive({
      mock_device.id,
      Notification:Report({
        notification_type = Notification.notification_type.ACCESS_CONTROL,
        event = Notification.event.access_control.NEW_PROGRAM_CODE_ENTERED_UNIQUE_CODE_FOR_LOCK_CONFIGURATION,
        event_parameter = "" }
      )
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
  end
)

test.register_coroutine_test(
  "Samsung: out-of-band NEW_USER_CODE_ADDED notification reaches user_code_event_handler",
  function()
    added()
    test.socket.zwave:__queue_receive({ mock_device.id,
      Notification:Report({
        notification_type = Notification.notification_type.ACCESS_CONTROL,
        event = Notification.event.access_control.NEW_USER_CODE_ADDED,
        event_parameter = string.char(1),
      })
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
  end,
  {
    min_api_version = 17
  })

test.run_registered_tests()
