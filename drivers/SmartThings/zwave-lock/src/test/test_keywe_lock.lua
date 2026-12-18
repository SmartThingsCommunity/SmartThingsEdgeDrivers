-- Copyright 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

local test = require "integration_test"
local capabilities = require "st.capabilities"
local t_utils = require "integration_test.utils"

local DoorLock = (require "st.zwave.CommandClass.DoorLock")({ version = 1 })
local Battery = (require "st.zwave.CommandClass.Battery")({ version = 1 })
local Notification = (require "st.zwave.CommandClass.Notification")({ version = 3 })
local UserCode = (require "st.zwave.CommandClass.UserCode")({ version = 1 })
local lock_utils = require "lock_utils.constants".DRIVER_STATE

test.disable_startup_messages()

local KEYWE_MANUFACTURER_ID = 0x037B
local KEYWE_PRODUCT_TYPE = 0x0002
local KEYWE_PRODUCT_ID = 0x0001

-- supported comand classes
local zwave_lock_endpoints = {
  {
    command_classes = {
      {value = DoorLock}
    }
  }
}

local mock_device = test.mock_device.build_test_zwave_device(
  {
    profile = t_utils.get_profile_definition("base-lock-tamper.yml"),
    _provisioning_state = "TYPED",
    zwave_endpoints = zwave_lock_endpoints,
    zwave_manufacturer_id = KEYWE_MANUFACTURER_ID,
    zwave_product_type = KEYWE_PRODUCT_TYPE,
    zwave_product_id = KEYWE_PRODUCT_ID,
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
  test.socket.capability:__expect_send(mock_device:generate_test_message("main", capabilities.tamperAlert.tamper.clear()))
  test.wait_for_events()
  assert(mock_device:get_field(lock_utils.SLGA_MIGRATED) == true, "Device should be marked as migrated")
end

test.register_coroutine_test(
  "Door Lock Operation Reports unlocked should be handled",
  function()
    added()
    test.socket.zwave:__queue_receive({mock_device.id,
      DoorLock:OperationReport({door_lock_mode = 0x00})
    })
    test.socket.capability:__expect_send(mock_device:generate_test_message("main", capabilities.lock.lock.unlocked()))
  end
)

test.register_coroutine_test(
  "Door Lock Operation Reports locked should be handled",
  function()
    added()
    test.socket.zwave:__queue_receive({mock_device.id,
      DoorLock:OperationReport({door_lock_mode = 0xFF})
    })
    test.socket.capability:__expect_send(mock_device:generate_test_message("main", capabilities.lock.lock.locked()))
  end
)

test.register_coroutine_test(
  "Lock notification reporting should be handled",
  function()
    added()
    test.socket.zwave:__queue_receive({ mock_device.id, Notification:Report({notification_type = 6, event = 24}) } )
    test.socket.capability:__expect_send(mock_device:generate_test_message("main", capabilities.lock.lock.unlocked({data={method="manual"}})))
    test.socket.zwave:__queue_receive({ mock_device.id, Notification:Report({notification_type = 6, event = 25}) } )
    test.socket.capability:__expect_send(mock_device:generate_test_message("main", capabilities.lock.lock.locked({data={method="manual"}})))
  end
,
    {
      min_api_version = 17
    })

-- keywe-lock.can_handle currently routes migrated devices to the legacy handlers, so the
-- subdriver's notification handler is exercised directly here.
test.register_coroutine_test(
  "Keywe: out-of-band NEW_USER_CODE_ADDED notification reaches user_code_event_handler",
  function()
    local cc = require "st.zwave.CommandClass"
    local keywe_lock = require "keywe-lock"
    local cmd = Notification:Report({
      notification_type = Notification.notification_type.ACCESS_CONTROL,
      event = Notification.event.access_control.NEW_USER_CODE_ADDED,
      event_parameter = string.char(1),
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
    local driver = test.driver_wrapper.driver_under_test
    local device = driver:get_device_info(mock_device.id)
    keywe_lock.zwave_handlers[cc.NOTIFICATION][Notification.REPORT](driver, device, cmd)
    test.wait_for_events()
  end,
  {
    min_api_version = 17
  })

test.run_registered_tests()
