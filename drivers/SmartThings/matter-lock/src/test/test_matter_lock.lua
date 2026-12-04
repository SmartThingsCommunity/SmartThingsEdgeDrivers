-- Copyright 2022 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0


local test = require "integration_test"
local capabilities = require "st.capabilities"
local t_utils = require "integration_test.utils"
local clusters = require "st.matter.clusters"
local version = require "version"
if version.api < 11 then
  clusters.DoorLock = require "DoorLock"
end

local mock_device_record = {
  profile = t_utils.get_profile_definition("lock-without-codes.yml"),
  manufacturer_info = {vendor_id = 0x101D, product_id = 0x1},
  endpoints = {
    {
      endpoint_id = 2,
      clusters = {
        {cluster_id = clusters.Basic.ID, cluster_type = "SERVER"},
      },
      device_types = {
        device_type_id = 0x0016, device_type_revision = 1, -- RootNode
      }
    },
    {
      endpoint_id = 10,
      clusters = {
        {cluster_id = clusters.DoorLock.ID, cluster_type = "SERVER", feature_map = 0x0000},
        {cluster_id = clusters.PowerSource.ID, cluster_type = "SERVER", feature_map = 10},
      },
    },
  },
}
local mock_device = test.mock_device.build_test_matter_device(mock_device_record)

local function test_init()
  test.disable_startup_messages()
  test.mock_device.add_test_device(mock_device)
  test.socket.device_lifecycle:__queue_receive({ mock_device.id, "added" })
  test.socket.capability:__expect_send(
    mock_device:generate_test_message("main", capabilities.tamperAlert.tamper.clear())
  )
  mock_device:expect_metadata_update({ profile = "lock-without-codes" })
  test.socket.device_lifecycle:__queue_receive({ mock_device.id, "init" })
  local subscribe_request = clusters.DoorLock.attributes.LockState:subscribe(mock_device)
  subscribe_request:merge(clusters.PowerSource.attributes.BatPercentRemaining:subscribe(mock_device))
  subscribe_request:merge(clusters.DoorLock.events.LockOperation:subscribe(mock_device))
  test.socket["matter"]:__expect_send({mock_device.id, subscribe_request})
  test.socket.device_lifecycle:__queue_receive({ mock_device.id, "doConfigure" })
  mock_device:expect_metadata_update({ provisioning_state = "PROVISIONED" })
end

test.set_test_init_function(test_init)

--TODO add tests for how we expect cota vs non cota devices
-- to function wrt lock/unlock commands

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
      message = {mock_device.id, clusters.DoorLock.server.commands.LockDoor(mock_device, 10)},
    },
  },
  {
     min_api_version = 15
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
        clusters.DoorLock.server.commands.UnlockDoor(mock_device, 10),
      },
    },
  },
  {
     min_api_version = 15
  }
)

test.register_message_test(
  "Handle received LockState.LOCKED from Matter device.", {
    {
      channel = "matter",
      direction = "receive",
      message = {
        mock_device.id,
        clusters.DoorLock.attributes.LockState:build_test_report_data(
          mock_device, 10, clusters.DoorLock.attributes.LockState.LOCKED
        ),
      },
    },
    {
      channel = "capability",
      direction = "send",
      message = mock_device:generate_test_message("main", capabilities.lock.lock.locked()),
    },
  },
  {
     min_api_version = 15
  }
)

test.register_message_test(
  "Handle received LockState.UNLOCKED from Matter device.", {
    {
      channel = "matter",
      direction = "receive",
      message = {
        mock_device.id,
        clusters.DoorLock.attributes.LockState:build_test_report_data(
          mock_device, 10, clusters.DoorLock.attributes.LockState.UNLOCKED
        ),
      },
    },
    {
      channel = "capability",
      direction = "send",
      message = mock_device:generate_test_message("main", capabilities.lock.lock.unlocked()),
    },
  },
  {
     min_api_version = 15
  }
)

test.register_message_test(
  "Handle received LockState.NOT_FULLY_LOCKED from Matter device.", {
    {
      channel = "matter",
      direction = "receive",
      message = {
        mock_device.id,
        clusters.DoorLock.attributes.LockState:build_test_report_data(
          mock_device, 10, clusters.DoorLock.attributes.LockState.NOT_FULLY_LOCKED
        ),
      },
    },
    {
      channel = "capability",
      direction = "send",
      message = mock_device:generate_test_message("main", capabilities.lock.lock.not_fully_locked()),
    },
  },
  {
     min_api_version = 15
  }
)

test.register_message_test(
  "Handle received LockState.UNLATCHED from Matter device.", {
    {
      channel = "matter",
      direction = "receive",
      message = {
        mock_device.id,
        clusters.DoorLock.attributes.LockState:build_test_report_data(
          mock_device, 10, clusters.DoorLock.attributes.LockState.UNLATCHED
        ),
      },
    },
    {
      channel = "capability",
      direction = "send",
      message = mock_device:generate_test_message("main", capabilities.lock.lock.unlocked()),
    },
  },
  {
     min_api_version = 15
  }
)

test.register_message_test(
  "Handle unknown LockState value from Matter device.", {
    {
      channel = "matter",
      direction = "receive",
      message = {
        mock_device.id,
        clusters.DoorLock.attributes.LockState:build_test_report_data(
          mock_device, 10, 0xFF
        ),
      },
    },
    {
      channel = "capability",
      direction = "send",
      message = mock_device:generate_test_message("main", capabilities.lock.lock.unknown()),
    },
  },
  {
     min_api_version = 15
  }
)

test.register_message_test(
  "Handle received BatPercentRemaining from device.", {
    {
      channel = "matter",
      direction = "receive",
      message = {
        mock_device.id,
        clusters.PowerSource.attributes.BatPercentRemaining:build_test_report_data(
          mock_device, 10, 150
        ),
      },
    },
    {
      channel = "capability",
      direction = "send",
      message = mock_device:generate_test_message(
        "main", capabilities.battery.battery(math.floor(150 / 2.0 + 0.5))
      ),
    },
  },
  {
     min_api_version = 15
  }
)

local function refresh_commands(dev)
  local req = clusters.DoorLock.attributes.LockState:read(dev)
  req:merge(clusters.PowerSource.attributes.BatPercentRemaining:read(dev))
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
     min_api_version = 15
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
          mock_device, 10, {alarm_code = AlarmCodeEnum.FRONT_ESCEUTCHEON_REMOVED}
        ),
      },
    },
    {
      channel = "capability",
      direction = "send",
      message = mock_device:generate_test_message("main", capabilities.tamperAlert.tamper.detected()),
    },
    {
      channel = "matter",
      direction = "receive",
      message = {
        mock_device.id,
        clusters.DoorLock.events.DoorLockAlarm:build_test_event_report(
          mock_device, 10, {alarm_code = AlarmCodeEnum.WRONG_CODE_ENTRY_LIMIT}
        ),
      },
    },
    {
      channel = "capability",
      direction = "send",
      message = mock_device:generate_test_message("main", capabilities.tamperAlert.tamper.detected()),
    },
    {
      channel = "matter",
      direction = "receive",
      message = {
        mock_device.id,
        clusters.DoorLock.events.DoorLockAlarm:build_test_event_report(
          mock_device, 10, {alarm_code = AlarmCodeEnum.FORCED_USER}
        ),
      },
    },
    {
      channel = "capability",
      direction = "send",
      message = mock_device:generate_test_message("main", capabilities.tamperAlert.tamper.detected()),
    },
    {
      channel = "matter",
      direction = "receive",
      message = {
        mock_device.id,
        clusters.DoorLock.events.DoorLockAlarm:build_test_event_report(
          mock_device, 10, {alarm_code = AlarmCodeEnum.DOOR_FORCED_OPEN}
        ),
      },
    },
    {
      channel = "capability",
      direction = "send",
      message = mock_device:generate_test_message("main", capabilities.tamperAlert.tamper.detected()),
    },
  },
  {
     min_api_version = 15
  }
)

local lock_operation_event = {
  lock_operation_type = clusters.DoorLock.types.LockOperationTypeEnum.UNLOCK,
  operation_source = clusters.DoorLock.types.OperationSourceEnum.MANUAL,
}
test.register_message_test(
  "Handle clear tamper alert detection.", {
    {
      channel = "matter",
      direction = "receive",
      message = {
        mock_device.id,
        clusters.DoorLock.events.DoorLockAlarm:build_test_event_report(
          mock_device, 10, {alarm_code = AlarmCodeEnum.FRONT_ESCEUTCHEON_REMOVED}
        ),
      },
    },
    {
      channel = "capability",
      direction = "send",
      message = mock_device:generate_test_message("main", capabilities.tamperAlert.tamper.detected()),
    },
    {
      channel = "matter",
      direction = "receive",
      message = {
        mock_device.id,
        clusters.DoorLock.events.LockOperation:build_test_event_report(mock_device, 10, lock_operation_event),
      },
    },
    {
      channel = "capability",
      direction = "send",
      message = mock_device:generate_test_message("main", capabilities.tamperAlert.tamper.clear()),
    },
  },
  {
     min_api_version = 15
  }
)

test.register_coroutine_test(
  "Added lifecycle event lock without codes",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_device.id, "added" })

    mock_device:expect_metadata_update({ profile = "lock-without-codes" })
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.tamperAlert.tamper.clear())
    )
  end,
  {
    min_api_version = 15
  }
)

test.run_registered_tests()
