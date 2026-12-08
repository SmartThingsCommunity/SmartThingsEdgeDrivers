-- Copyright 2023 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0


local test = require "integration_test"
test.set_rpc_version(0)
local capabilities = require "st.capabilities"
local t_utils = require "integration_test.utils"
local clusters = require "st.matter.clusters"
local version = require "version"
if version.api < 11 then
  clusters.DoorLock = require "DoorLock"
end
local cluster_base = require "st.matter.cluster_base"

local mock_device = test.mock_device.build_test_matter_device({
  profile = t_utils.get_profile_definition("lock-user-pin.yml"),
  manufacturer_info = {
    vendor_id = 0x115f,
    product_id = 0x2802,
  },
  endpoints = {
    {
      endpoint_id = 0,
      clusters = {
        { cluster_id = clusters.Basic.ID, cluster_type = "SERVER" },
      },
      device_types = {
        { device_type_id = 0x0016, device_type_revision = 1 } -- RootNode
      }
    },
    {
      endpoint_id = 1,
      clusters = {
        {
          cluster_id = clusters.DoorLock.ID,
          cluster_type = "SERVER",
          cluster_revision = 1,
          feature_map = clusters.DoorLock.types.Feature.PIN_CREDENTIAL |
            clusters.DoorLock.types.Feature.USER
        }
      },
      device_types = {
        { device_type_id = 0x000A, device_type_revision = 1 } -- Door Lock
      }
    }
  }
})

local DoorLockFeatureMapAttr = {ID = 0xFFFC, cluster = clusters.DoorLock.ID}
local function test_init()
  test.disable_startup_messages()
  -- subscribe request
  local subscribe_request = clusters.DoorLock.attributes.LockState:subscribe(mock_device)
  subscribe_request:merge(clusters.DoorLock.attributes.OperatingMode:subscribe(mock_device))
  subscribe_request:merge(clusters.DoorLock.attributes.NumberOfTotalUsersSupported:subscribe(mock_device))
  subscribe_request:merge(clusters.DoorLock.attributes.NumberOfPINUsersSupported:subscribe(mock_device))
  subscribe_request:merge(clusters.DoorLock.attributes.MaxPINCodeLength:subscribe(mock_device))
  subscribe_request:merge(clusters.DoorLock.attributes.MinPINCodeLength:subscribe(mock_device))
  subscribe_request:merge(clusters.DoorLock.attributes.RequirePINforRemoteOperation:subscribe(mock_device))
  subscribe_request:merge(cluster_base.subscribe(mock_device, nil, DoorLockFeatureMapAttr.cluster, DoorLockFeatureMapAttr.ID))
  subscribe_request:merge(clusters.DoorLock.events.LockOperation:subscribe(mock_device))
  subscribe_request:merge(clusters.DoorLock.events.DoorLockAlarm:subscribe(mock_device))
  subscribe_request:merge(clusters.DoorLock.events.LockUserChange:subscribe(mock_device))
  -- add test device
  test.mock_device.add_test_device(mock_device)
  test.socket.matter:__expect_send({mock_device.id, subscribe_request})
  -- actual onboarding flow
  test.socket.device_lifecycle:__queue_receive({ mock_device.id, "added" })
  test.socket.capability:__expect_send(
    mock_device:generate_test_message("main", capabilities.lockAlarm.alarm.clear({state_change = true}))
  )
  test.socket.device_lifecycle:__queue_receive({ mock_device.id, "init" })
  test.socket.matter:__expect_send({mock_device.id, subscribe_request})
  test.socket.device_lifecycle:__queue_receive({ mock_device.id, "doConfigure" })
  test.socket.capability:__expect_send(
    mock_device:generate_test_message("main", capabilities.lock.supportedLockCommands({"lock", "unlock"}, {visibility = {displayed = false}}))
  )
  mock_device:expect_metadata_update({ profile = "lock-user-pin" })
  mock_device:expect_metadata_update({ provisioning_state = "PROVISIONED" })
end

test.set_test_init_function(test_init)

test.register_message_test(
  "Handle Lock command received from SmartThings.", {
    {
      channel = "capability",
      direction = "receive",
      message = {
        mock_device.id,
        {capability = "lock", component = "main", command = "lock", args = {}},
      },
    },
    {
      channel = "matter",
      direction = "send",
      message = {mock_device.id, clusters.DoorLock.server.commands.LockDoor(mock_device, 1)},
    },
  },
  {
     min_api_version = 14
  }
)

test.register_message_test(
  "Handle Unlock command received from SmartThings.", {
    {
      channel = "capability",
      direction = "receive",
      message = {
        mock_device.id,
        {capability = "lock", component = "main", command = "unlock", args = {}},
      },
    },
    {
      channel = "matter",
      direction = "send",
      message = {
        mock_device.id,
        clusters.DoorLock.server.commands.UnlockDoor(mock_device, 1),
      },
    },
  },
  {
     min_api_version = 14
  }
)

test.register_coroutine_test(
  "Handle received LockState.LOCKED from Matter device.",
  function()
    test.socket.matter:__queue_receive(
      {
        mock_device.id,
        clusters.DoorLock.attributes.LockState:build_test_report_data(
          mock_device, 1, clusters.DoorLock.attributes.LockState.LOCKED
        ),
      }
    )
    test.timer.__create_and_queue_test_time_advance_timer(1, "oneshot")
    test.mock_time.advance_time(1)
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.lock.lock.locked())
    )
  end,
  {
     min_api_version = 14
  }
)

test.register_coroutine_test(
  "Handle received LockState.UNLOCKED from Matter device.",
  function()
    test.socket.matter:__queue_receive(
      {
        mock_device.id,
        clusters.DoorLock.attributes.LockState:build_test_report_data(
          mock_device, 1, clusters.DoorLock.attributes.LockState.UNLOCKED
        ),
      }
    )
    test.timer.__create_and_queue_test_time_advance_timer(1, "oneshot")
    test.mock_time.advance_time(1)
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.lock.lock.unlocked())
    )
  end,
  {
     min_api_version = 14
  }
)

test.register_coroutine_test(
  "Handle received LockState.NOT_FULLY_LOCKED from Matter device.",
  function()
    test.socket.matter:__queue_receive(
      {
        mock_device.id,
        clusters.DoorLock.attributes.LockState:build_test_report_data(
          mock_device, 1, clusters.DoorLock.attributes.LockState.NOT_FULLY_LOCKED
        ),
      }
    )
    test.timer.__create_and_queue_test_time_advance_timer(1, "oneshot")
    test.mock_time.advance_time(1)
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.lock.lock.not_fully_locked())
    )
  end,
  {
     min_api_version = 14
  }
)

local function refresh_commands(dev)
  local req = clusters.DoorLock.attributes.LockState:read(dev)
  return req
end

test.register_message_test(
  "Handle received refresh.", {
    {
      channel = "capability",
      direction = "receive",
      message = {
        mock_device.id,
        {capability = "refresh", component = "main", command = "refresh", args = {}},
      },
    },
    {
      channel = "matter",
      direction = "send",
      message = {mock_device.id, refresh_commands(mock_device)},
    },
  },
  {
     min_api_version = 14
  }
)

local AlarmCodeEnum = clusters.DoorLock.types.AlarmCodeEnum
test.register_message_test(
  "Handle DoorLockAlarm event from Matter device.", {
    {
      channel = "matter",
      direction = "receive",
      message = {
        mock_device.id,
        clusters.DoorLock.events.DoorLockAlarm:build_test_event_report(
          mock_device, 1, {alarm_code = AlarmCodeEnum.LOCK_JAMMED}
        ),
      },
    },
    {
      channel = "capability",
      direction = "send",
      message = mock_device:generate_test_message(
        "main",
        capabilities.lockAlarm.alarm.unableToLockTheDoor({state_change = true})
      ),
    },
    {
      channel = "matter",
      direction = "receive",
      message = {
        mock_device.id,
        clusters.DoorLock.events.DoorLockAlarm:build_test_event_report(
          mock_device, 1, {alarm_code = AlarmCodeEnum.LOCK_FACTORY_RESET}
        ),
      },
    },
    {
      channel = "capability",
      direction = "send",
      message = mock_device:generate_test_message(
        "main",
        capabilities.lockAlarm.alarm.lockFactoryReset({state_change = true})
      ),
    },
    {
      channel = "matter",
      direction = "receive",
      message = {
        mock_device.id,
        clusters.DoorLock.events.DoorLockAlarm:build_test_event_report(
          mock_device, 1, {alarm_code = AlarmCodeEnum.WRONG_CODE_ENTRY_LIMIT}
        ),
      },
    },
    {
      channel = "capability",
      direction = "send",
      message = mock_device:generate_test_message(
        "main",
        capabilities.lockAlarm.alarm.attemptsExceeded({state_change = true})
      ),
    },
    {
      channel = "matter",
      direction = "receive",
      message = {
        mock_device.id,
        clusters.DoorLock.events.DoorLockAlarm:build_test_event_report(
          mock_device, 1, {alarm_code = AlarmCodeEnum.FRONT_ESCEUTCHEON_REMOVED}
        ),
      },
    },
    {
      channel = "capability",
      direction = "send",
      message = mock_device:generate_test_message(
        "main",
        capabilities.lockAlarm.alarm.damaged({state_change = true})
      ),
    },
    {
      channel = "matter",
      direction = "receive",
      message = {
        mock_device.id,
        clusters.DoorLock.events.DoorLockAlarm:build_test_event_report(
          mock_device, 1, {alarm_code = AlarmCodeEnum.DOOR_FORCED_OPEN}
        ),
      },
    },
    {
      channel = "capability",
      direction = "send",
      message = mock_device:generate_test_message(
        "main",
        capabilities.lockAlarm.alarm.forcedOpeningAttempt({state_change = true})
      ),
    },
  },
  {
     min_api_version = 14
  }
)

test.register_coroutine_test(
  "Added lifecycle event lock nocodes nobattery",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_device.id, "added" })

    test.socket.capability:__expect_send(
      mock_device:generate_test_message(
        "main",
        capabilities.lockAlarm.alarm.clear({state_change = true})
      )
    )
end,
{
   min_api_version = 14
}
)

test.run_registered_tests()
