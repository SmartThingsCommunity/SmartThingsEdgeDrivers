-- Copyright 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0
--
-- Tests for zwave-alarm-v1-lock/init.lua (Alarm v1 reports on SLGA-migrated devices)
-- Covers:
--   • Alarm type 21 (manual lock), level 2 (one-touch exterior keypad) → locked / keypad
--   • Alarm type 21 (manual lock), level 1 (thumb-turn / key) → locked / manual
--   • Alarm type 22 (manual unlock) → unlocked / manual

local test         = require "integration_test"
local t_utils      = require "integration_test.utils"
local capabilities = require "st.capabilities"
local zw           = require "st.zwave"
local constants    = require "lock_utils.constants"

--- @type st.zwave.CommandClass.Alarm
local Alarm        = (require "st.zwave.CommandClass.Alarm")({ version = 1 })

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
  profile         = t_utils.get_profile_definition("base-lock.yml"),
  zwave_endpoints = zwave_lock_endpoints,
})

local function test_init()
  test.disable_startup_messages()
  test.mock_device.add_test_device(mock_device)
  mock_device:set_field(constants.DRIVER_STATE.SLGA_MIGRATED, true, {})
end
test.set_test_init_function(test_init)

test.register_coroutine_test(
  "Alarm type 21 level 2 (one-touch keypad lock) emits locked with keypad method",
  function()
    test.socket.zwave:__queue_receive({
      mock_device.id,
      Alarm:Report({ alarm_type = 21, alarm_level = 2 }),
    })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lock.lock.locked({ data = { method = "keypad" } })
      )
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "Alarm type 21 level 1 (thumb-turn or key lock) emits locked with manual method",
  function()
    test.socket.zwave:__queue_receive({
      mock_device.id,
      Alarm:Report({ alarm_type = 21, alarm_level = 1 }),
    })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lock.lock.locked({ data = { method = "manual" } })
      )
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "Alarm type 22 (manual unlock) emits unlocked with manual method",
  function()
    test.socket.zwave:__queue_receive({
      mock_device.id,
      Alarm:Report({ alarm_type = 22, alarm_level = 1 }),
    })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main",
        capabilities.lock.lock.unlocked({ data = { method = "manual" } })
      )
    )
    test.wait_for_events()
  end,
  {
    min_api_version = 15
  }
)

test.run_registered_tests()
