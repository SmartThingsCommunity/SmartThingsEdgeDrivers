-- Copyright 2025 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

local test = require "integration_test"
local capabilities = require "st.capabilities"
local clusters = require "st.matter.clusters"
local version = require "version"
if version.api < 11 then
  clusters.DoorLock = require "DoorLock"
end
local t_utils = require "integration_test.utils"
local uint32 = require "st.matter.data_types.Uint32"
local cluster_base = require "st.matter.cluster_base"
local DoorLock = clusters.DoorLock

local mock_device = test.mock_device.build_test_matter_device({
  profile = t_utils.get_profile_definition("lock.yml"),
  manufacturer_info = {
    vendor_id = 0x147F,
    product_id = 0x0001,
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
          cluster_id = DoorLock.ID,
          cluster_type = "SERVER",
          cluster_revision = 1,
          feature_map = 0x0,
        },
        {
          cluster_id = clusters.PowerSource.ID,
          cluster_type = "SERVER",
          feature_map = 10
        },
      },
      device_types = {
        { device_type_id = 0x000A, device_type_revision = 1 } -- Door Lock
      }
    }
  }
})

local mock_device_unlatch = test.mock_device.build_test_matter_device({
  profile = t_utils.get_profile_definition("lock-unlatch.yml"),
  manufacturer_info = {
    vendor_id = 0x147F,
    product_id = 0x0001,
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
          cluster_id = DoorLock.ID,
          cluster_type = "SERVER",
          cluster_revision = 1,
          feature_map = 0x1000, -- UNLATCH
        },
        {
          cluster_id = clusters.PowerSource.ID,
          cluster_type = "SERVER",
          feature_map = 10
        },
      },
      device_types = {
        { device_type_id = 0x000A, device_type_revision = 1 } -- Door Lock
      }
    }
  }
})

local mock_device_user_pin = test.mock_device.build_test_matter_device({
  profile = t_utils.get_profile_definition("lock-user-pin.yml"),
  manufacturer_info = {
    vendor_id = 0x147F,
    product_id = 0x0001,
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
          cluster_id = DoorLock.ID,
          cluster_type = "SERVER",
          cluster_revision = 1,
          feature_map = 0x0181, -- PIN & USR & COTA
        },
        {
          cluster_id = clusters.PowerSource.ID,
          cluster_type = "SERVER",
          feature_map = 10
        },
      },
      device_types = {
        { device_type_id = 0x000A, device_type_revision = 1 } -- Door Lock
      }
    }
  }
})

local mock_device_user_pin_schedule_unlatch = test.mock_device.build_test_matter_device({
  profile = t_utils.get_profile_definition("lock-user-pin-schedule-unlatch.yml"),
  manufacturer_info = {
    vendor_id = 0x147F,
    product_id = 0x0001,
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
          cluster_id = DoorLock.ID,
          cluster_type = "SERVER",
          cluster_revision = 1,
          feature_map = 0x1591, -- PIN & USR & COTA & WDSCH & YDSCH & UNLATCH
        },
        {
          cluster_id = clusters.PowerSource.ID,
          cluster_type = "SERVER",
          feature_map = 10
        },
      },
      device_types = {
        { device_type_id = 0x000A, device_type_revision = 1 } -- Door Lock
      }
    }
  }
})

local mock_device_modular = test.mock_device.build_test_matter_device({
  profile = t_utils.get_profile_definition("lock-modular-embedded-unlatch.yml"),
  manufacturer_info = {
    vendor_id = 0x147F,
    product_id = 0x0001,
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
          cluster_id = DoorLock.ID,
          cluster_type = "SERVER",
          cluster_revision = 1,
          feature_map = 0x1591, -- PIN & USR & COTA & WDSCH & YDSCH & UNLATCH
        },
        {
          cluster_id = clusters.PowerSource.ID,
          cluster_type = "SERVER",
          feature_map = 10
        },
      },
      device_types = {
        { device_type_id = 0x000A, device_type_revision = 1 } -- Door Lock
      }
    }
  }
})

local DoorLockFeatureMapAttr = {ID = 0xFFFC, cluster = DoorLock.ID}
local function test_init()
  test.disable_startup_messages()
  -- subscribe request
  local subscribe_request = DoorLock.attributes.LockState:subscribe(mock_device)
  subscribe_request:merge(DoorLock.attributes.OperatingMode:subscribe(mock_device))
  subscribe_request:merge(cluster_base.subscribe(mock_device, nil, DoorLockFeatureMapAttr.cluster, DoorLockFeatureMapAttr.ID))
  subscribe_request:merge(DoorLock.events.LockOperation:subscribe(mock_device))
  subscribe_request:merge(DoorLock.events.DoorLockAlarm:subscribe(mock_device))
  subscribe_request:merge(clusters.PowerSource.attributes.AttributeList:subscribe(mock_device))

  -- add test device
  test.mock_device.add_test_device(mock_device)
  -- actual onboarding flow
  test.socket.device_lifecycle:__queue_receive({ mock_device.id, "added" })
  test.socket.capability:__expect_send(
    mock_device:generate_test_message("main", capabilities.lockAlarm.alarm.clear({state_change = true}))
  )
  test.socket.device_lifecycle:__queue_receive({ mock_device.id, "init" })
  test.socket.matter:__expect_send({mock_device.id, subscribe_request})
  test.socket.device_lifecycle:__queue_receive({ mock_device.id, "doConfigure" })
  mock_device:expect_metadata_update({ provisioning_state = "PROVISIONED" })
end

local function test_init_unlatch()
  test.disable_startup_messages()
  -- subscribe request
  local subscribe_request = DoorLock.attributes.LockState:subscribe(mock_device_unlatch)
  subscribe_request:merge(DoorLock.attributes.OperatingMode:subscribe(mock_device_unlatch))
  subscribe_request:merge(cluster_base.subscribe(mock_device_unlatch, nil, DoorLockFeatureMapAttr.cluster, DoorLockFeatureMapAttr.ID))
  subscribe_request:merge(DoorLock.events.LockOperation:subscribe(mock_device_unlatch))
  subscribe_request:merge(DoorLock.events.DoorLockAlarm:subscribe(mock_device_unlatch))
  subscribe_request:merge(clusters.PowerSource.attributes.AttributeList:subscribe(mock_device_unlatch))

  -- add test device, handle initial subscribe
  test.mock_device.add_test_device(mock_device_unlatch)
  -- actual onboarding flow
  test.socket.device_lifecycle:__queue_receive({ mock_device_unlatch.id, "added" })
  test.socket.capability:__expect_send(
    mock_device_unlatch:generate_test_message("main", capabilities.lockAlarm.alarm.clear({state_change = true}))
  )
  test.socket.device_lifecycle:__queue_receive({ mock_device_unlatch.id, "init" })
  test.socket.matter:__expect_send({mock_device_unlatch.id, subscribe_request})
  test.socket.device_lifecycle:__queue_receive({ mock_device_unlatch.id, "doConfigure" })
  mock_device_unlatch:expect_metadata_update({ provisioning_state = "PROVISIONED" })
end

local function test_init_user_pin()
  test.disable_startup_messages()
  -- subscribe request
  local subscribe_request = DoorLock.attributes.LockState:subscribe(mock_device_user_pin)
  subscribe_request:merge(DoorLock.attributes.OperatingMode:subscribe(mock_device_user_pin))
  subscribe_request:merge(DoorLock.attributes.NumberOfTotalUsersSupported:subscribe(mock_device_user_pin))
  subscribe_request:merge(DoorLock.attributes.NumberOfPINUsersSupported:subscribe(mock_device_user_pin))
  subscribe_request:merge(DoorLock.attributes.MaxPINCodeLength:subscribe(mock_device_user_pin))
  subscribe_request:merge(DoorLock.attributes.MinPINCodeLength:subscribe(mock_device_user_pin))
  subscribe_request:merge(DoorLock.attributes.RequirePINforRemoteOperation:subscribe(mock_device_user_pin))
  subscribe_request:merge(cluster_base.subscribe(mock_device_user_pin, nil, DoorLockFeatureMapAttr.cluster, DoorLockFeatureMapAttr.ID))
  subscribe_request:merge(DoorLock.events.LockOperation:subscribe(mock_device_user_pin))
  subscribe_request:merge(DoorLock.events.DoorLockAlarm:subscribe(mock_device_user_pin))
  subscribe_request:merge(DoorLock.events.LockUserChange:subscribe(mock_device_user_pin))
  subscribe_request:merge(clusters.PowerSource.attributes.AttributeList:subscribe(mock_device_user_pin))

  -- add test device
  test.mock_device.add_test_device(mock_device_user_pin)
  -- actual onboarding flow
  test.socket.device_lifecycle:__queue_receive({ mock_device_user_pin.id, "added" })
  test.socket.capability:__expect_send(
    mock_device_user_pin:generate_test_message("main", capabilities.lockAlarm.alarm.clear({state_change = true}))
  )
  test.socket.device_lifecycle:__queue_receive({ mock_device_user_pin.id, "init" })
  test.socket.matter:__expect_send({mock_device_user_pin.id, subscribe_request})
  test.socket.device_lifecycle:__queue_receive({ mock_device_user_pin.id, "doConfigure" })
  mock_device_user_pin:expect_metadata_update({ provisioning_state = "PROVISIONED" })
end

local function test_init_user_pin_schedule_unlatch()
  test.disable_startup_messages()
  -- subscribe request
  local subscribe_request = DoorLock.attributes.LockState:subscribe(mock_device_user_pin_schedule_unlatch)
  subscribe_request:merge(DoorLock.attributes.OperatingMode:subscribe(mock_device_user_pin_schedule_unlatch))
  subscribe_request:merge(DoorLock.attributes.NumberOfTotalUsersSupported:subscribe(mock_device_user_pin_schedule_unlatch))
  subscribe_request:merge(DoorLock.attributes.NumberOfPINUsersSupported:subscribe(mock_device_user_pin_schedule_unlatch))
  subscribe_request:merge(DoorLock.attributes.MaxPINCodeLength:subscribe(mock_device_user_pin_schedule_unlatch))
  subscribe_request:merge(DoorLock.attributes.MinPINCodeLength:subscribe(mock_device_user_pin_schedule_unlatch))
  subscribe_request:merge(DoorLock.attributes.RequirePINforRemoteOperation:subscribe(mock_device_user_pin_schedule_unlatch))
  subscribe_request:merge(DoorLock.attributes.NumberOfWeekDaySchedulesSupportedPerUser:subscribe(mock_device_user_pin_schedule_unlatch))
  subscribe_request:merge(DoorLock.attributes.NumberOfYearDaySchedulesSupportedPerUser:subscribe(mock_device_user_pin_schedule_unlatch))
  subscribe_request:merge(cluster_base.subscribe(mock_device_user_pin_schedule_unlatch, nil, DoorLockFeatureMapAttr.cluster, DoorLockFeatureMapAttr.ID))
  subscribe_request:merge(DoorLock.events.LockOperation:subscribe(mock_device_user_pin_schedule_unlatch))
  subscribe_request:merge(DoorLock.events.DoorLockAlarm:subscribe(mock_device_user_pin_schedule_unlatch))
  subscribe_request:merge(DoorLock.events.LockUserChange:subscribe(mock_device_user_pin_schedule_unlatch))
  subscribe_request:merge(clusters.PowerSource.attributes.AttributeList:subscribe(mock_device_user_pin_schedule_unlatch))

  -- add test device
  test.mock_device.add_test_device(mock_device_user_pin_schedule_unlatch)
  -- actual onboarding flow
  test.socket.device_lifecycle:__queue_receive({ mock_device_user_pin_schedule_unlatch.id, "added" })
  test.socket.capability:__expect_send(
    mock_device_user_pin_schedule_unlatch:generate_test_message("main", capabilities.lockAlarm.alarm.clear({state_change = true}))
  )
  test.socket.device_lifecycle:__queue_receive({ mock_device_user_pin_schedule_unlatch.id, "init" })
  test.socket.matter:__expect_send({mock_device_user_pin_schedule_unlatch.id, subscribe_request})
  test.socket.device_lifecycle:__queue_receive({ mock_device_user_pin_schedule_unlatch.id, "doConfigure" })
  mock_device_user_pin_schedule_unlatch:expect_metadata_update({ provisioning_state = "PROVISIONED" })
end

local function test_init_modular()
  test.disable_startup_messages()
  -- subscribe request
  local subscribe_request = DoorLock.attributes.LockState:subscribe(mock_device_modular)
  subscribe_request:merge(DoorLock.attributes.OperatingMode:subscribe(mock_device_modular))
  subscribe_request:merge(cluster_base.subscribe(mock_device_modular, nil, DoorLockFeatureMapAttr.cluster, DoorLockFeatureMapAttr.ID))
  subscribe_request:merge(DoorLock.events.LockOperation:subscribe(mock_device_modular))
  subscribe_request:merge(DoorLock.events.DoorLockAlarm:subscribe(mock_device_modular))
  subscribe_request:merge(clusters.PowerSource.attributes.AttributeList:subscribe(mock_device_modular))

  -- add test device
  test.mock_device.add_test_device(mock_device_modular)
  -- actual onboarding flow
  test.socket.device_lifecycle:__queue_receive({ mock_device_modular.id, "added" })
  test.socket.capability:__expect_send(
    mock_device_modular:generate_test_message("main", capabilities.lockAlarm.alarm.clear({state_change = true}))
  )
  test.socket.device_lifecycle:__queue_receive({ mock_device_modular.id, "init" })
  test.socket.matter:__expect_send({mock_device_modular.id, subscribe_request})
  test.socket.device_lifecycle:__queue_receive({ mock_device_modular.id, "doConfigure" })
  mock_device_modular:expect_metadata_update({ provisioning_state = "PROVISIONED" })
end

test.set_test_init_function(test_init)

test.register_coroutine_test(
  "Test modular lock profile change when BatChargeLevel attribute is available",
  function()
    test.socket.matter:__queue_receive(
      {
        mock_device.id,
        clusters.PowerSource.attributes.AttributeList:build_test_report_data(mock_device, 1,
          {
            uint32(0),
            uint32(1),
            uint32(2),
            uint32(14), -- BatChargeLevel
            uint32(31),
            uint32(65528),
            uint32(65529),
            uint32(65531),
            uint32(65532),
            uint32(65533),
          })
      }
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.lock.supportedLockValues({"locked", "unlocked", "not fully locked"}, {visibility = {displayed = false}}))
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.lock.supportedLockCommands({"lock", "unlock"}, {visibility = {displayed = false}}))
    )
    mock_device:expect_metadata_update({ profile = "lock-modular", optional_component_capabilities = {{"main", {"batteryLevel"}}} })
  end,
  {
     min_api_version = 15
  }
)

test.register_coroutine_test(
  "Test modular lock profile change when BatChargeLevel and BatPercentRemaining attributes are available",
  function()
    test.socket.matter:__queue_receive(
      {
        mock_device.id,
        clusters.PowerSource.attributes.AttributeList:build_test_report_data(mock_device, 1,
          {
            uint32(0),
            uint32(1),
            uint32(2),
            uint32(12), -- BatPercentRemaining
            uint32(14), -- BatChargeLevel
            uint32(31),
            uint32(65528),
            uint32(65529),
            uint32(65531),
            uint32(65532),
            uint32(65533),
          })
      }
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.lock.supportedLockValues({"locked", "unlocked", "not fully locked"}, {visibility = {displayed = false}}))
    )
    test.socket.capability:__expect_send(
      mock_device:generate_test_message("main", capabilities.lock.supportedLockCommands({"lock", "unlock"}, {visibility = {displayed = false}}))
    )
    mock_device:expect_metadata_update({ profile = "lock-modular", optional_component_capabilities = {{"main", {"battery"}}} })
  end,
  {
     min_api_version = 15
  }
)

test.register_coroutine_test(
  "Test lock-unlatch profile change with unlatch when BatChargeLevel attribute is available",
  function()
    test.socket.matter:__queue_receive(
      {
        mock_device_unlatch.id,
        clusters.PowerSource.attributes.AttributeList:build_test_report_data(mock_device_unlatch, 1,
          {
            uint32(0),
            uint32(1),
            uint32(2),
            uint32(14), -- BatChargeLevel
            uint32(31),
            uint32(65528),
            uint32(65529),
            uint32(65531),
            uint32(65532),
            uint32(65533),
          })
      }
    )
    test.socket.capability:__expect_send(
      mock_device_unlatch:generate_test_message("main", capabilities.lock.supportedLockValues({"locked", "unlocked", "unlatched", "not fully locked"}, {visibility = {displayed = false}}))
    )
    test.socket.capability:__expect_send(
      mock_device_unlatch:generate_test_message("main", capabilities.lock.supportedLockCommands({"lock", "unlock", "unlatch"}, {visibility = {displayed = false}}))
    )
    mock_device_unlatch:expect_metadata_update({ profile = "lock-modular-embedded-unlatch", optional_component_capabilities = {{"main", {"batteryLevel"}}} })
  end,
  {
    test_init = test_init_unlatch,
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "Test modular lock profile change with unlatch when BatChargeLevel and BatPercentRemaining attributes are available",
  function()
    test.socket.matter:__queue_receive(
      {
        mock_device_unlatch.id,
        clusters.PowerSource.attributes.AttributeList:build_test_report_data(mock_device_unlatch, 1,
          {
            uint32(0),
            uint32(1),
            uint32(2),
            uint32(12), -- BatPercentRemaining
            uint32(14), -- BatChargeLevel
            uint32(31),
            uint32(65528),
            uint32(65529),
            uint32(65531),
            uint32(65532),
            uint32(65533),
          })
      }
    )
    test.socket.capability:__expect_send(
      mock_device_unlatch:generate_test_message("main", capabilities.lock.supportedLockValues({"locked", "unlocked", "unlatched", "not fully locked"}, {visibility = {displayed = false}}))
    )
    test.socket.capability:__expect_send(
      mock_device_unlatch:generate_test_message("main", capabilities.lock.supportedLockCommands({"lock", "unlock", "unlatch"}, {visibility = {displayed = false}}))
    )
    mock_device_unlatch:expect_metadata_update({ profile = "lock-modular-embedded-unlatch", optional_component_capabilities = {{"main", {"battery"}}} })
  end,
  {
    test_init = test_init_unlatch,
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "Test lock-user-pin profile change when BatChargeLevel and BatPercentRemaining attributes are available",
  function()
    test.socket.matter:__queue_receive(
      {
        mock_device_user_pin.id,
        clusters.PowerSource.attributes.AttributeList:build_test_report_data(mock_device_user_pin, 1,
          {
            uint32(0),
            uint32(1),
            uint32(2),
            uint32(12), -- BatPercentRemaining
            uint32(14), -- BatChargeLevel
            uint32(31),
            uint32(65528),
            uint32(65529),
            uint32(65531),
            uint32(65532),
            uint32(65533),
          })
      }
    )
    test.socket.capability:__expect_send(
      mock_device_user_pin:generate_test_message("main", capabilities.lock.supportedLockValues({"locked", "unlocked", "not fully locked"}, {visibility = {displayed = false}}))
    )
    test.socket.capability:__expect_send(
      mock_device_user_pin:generate_test_message("main", capabilities.lock.supportedLockCommands({"lock", "unlock"}, {visibility = {displayed = false}}))
    )
    mock_device_user_pin:expect_metadata_update({ profile = "lock-modular", optional_component_capabilities = {{"main", {"lockUsers", "lockCredentials", "battery"}}} })
  end,
  {
    test_init = test_init_user_pin,
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "Test modular lock profile change with user, pin. schedule, and unlatch supported when BatChargeLevel and BatPercentRemaining attributes are available",
  function()
    test.socket.matter:__queue_receive(
      {
        mock_device_user_pin_schedule_unlatch.id,
        clusters.PowerSource.attributes.AttributeList:build_test_report_data(mock_device_user_pin_schedule_unlatch, 1,
          {
            uint32(0),
            uint32(1),
            uint32(2),
            uint32(12), -- BatPercentRemaining
            uint32(14), -- BatChargeLevel
            uint32(31),
            uint32(65528),
            uint32(65529),
            uint32(65531),
            uint32(65532),
            uint32(65533),
          })
      }
    )
    test.socket.capability:__expect_send(
      mock_device_user_pin_schedule_unlatch:generate_test_message("main", capabilities.lock.supportedLockValues({"locked", "unlocked", "unlatched", "not fully locked"}, {visibility = {displayed = false}}))
    )
    test.socket.capability:__expect_send(
      mock_device_user_pin_schedule_unlatch:generate_test_message("main", capabilities.lock.supportedLockCommands({"lock", "unlock", "unlatch"}, {visibility = {displayed = false}}))
    )
    mock_device_user_pin_schedule_unlatch:expect_metadata_update({ profile = "lock-modular-embedded-unlatch", optional_component_capabilities = {{"main", {"lockUsers", "lockCredentials", "lockSchedules", "battery"}}} })

  end,
  {
    test_init = test_init_user_pin_schedule_unlatch,
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "Test modular lock profile update (modular to modular) with user, pin. schedule, and unlatch supported. Ensure infoChanged updates subscription",
  function()
    test.socket.matter:__queue_receive(
      {
        mock_device_modular.id,
        clusters.PowerSource.attributes.AttributeList:build_test_report_data(mock_device_modular, 1,
          {
            uint32(0),
            uint32(1),
            uint32(2),
            uint32(12), -- BatPercentRemaining
            uint32(14), -- BatChargeLevel
            uint32(31),
            uint32(65528),
            uint32(65529),
            uint32(65531),
            uint32(65532),
            uint32(65533),
          })
      }
    )
    test.socket.capability:__expect_send(
      mock_device_modular:generate_test_message("main", capabilities.lock.supportedLockValues({"locked", "unlocked", "unlatched", "not fully locked"}, {visibility = {displayed = false}}))
    )
    test.socket.capability:__expect_send(
      mock_device_modular:generate_test_message("main", capabilities.lock.supportedLockCommands({"lock", "unlock", "unlatch"}, {visibility = {displayed = false}}))
    )
    mock_device_modular:expect_metadata_update({ profile = "lock-modular-embedded-unlatch", optional_component_capabilities = {{"main", {"lockUsers", "lockCredentials", "lockSchedules", "battery"}}} })
  end,
  {
    test_init = test_init_modular,
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "No component-capability update and no profile ID update should not cause a re-subscribe in infoChanged handler", function()
    -- simulate no actual change
    test.socket.device_lifecycle:__queue_receive(mock_device_modular:generate_info_changed({}))
  end,
  {
    test_init = test_init_modular,
    min_api_version = 15
  }
)

test.register_coroutine_test(
  "Component-capability update without profile ID update should cause re-subscribe in infoChanged handler", function()
    test.socket.device_lifecycle:__queue_receive(mock_device_modular:generate_info_changed(
      {profile = {id = "00000000-1111-2222-3333-000000000010", components = { main = {capabilities={
        ["lock"]= {id="lock", version=1}, ["lockAlarm"] = {id="lockAlarm", version=1}, ["remoteControlStatus"] = {id="remoteControlStatus", version=1},
        ["lockUsers"] = {id="lockUsers", version=1}, ["lockCredentials"] = {id="lockCredentials", version=1}, ["lockSchedules"] = {id="lockSchedules", version=1},
        ["battery"] = {id="battery", version=1}, ["firmwareUpdate"] = {id="firmwareUpdate", version=1}, ["refresh"] = {id="refresh", version=1}}}}}})
    )
    local subscribe_request = DoorLock.attributes.LockState:subscribe(mock_device_modular)
    subscribe_request:merge(DoorLock.attributes.OperatingMode:subscribe(mock_device_modular))
    subscribe_request:merge(DoorLock.attributes.NumberOfTotalUsersSupported:subscribe(mock_device_modular))
    subscribe_request:merge(DoorLock.attributes.NumberOfPINUsersSupported:subscribe(mock_device_modular))
    subscribe_request:merge(DoorLock.attributes.MaxPINCodeLength:subscribe(mock_device_modular))
    subscribe_request:merge(DoorLock.attributes.MinPINCodeLength:subscribe(mock_device_modular))
    subscribe_request:merge(DoorLock.attributes.RequirePINforRemoteOperation:subscribe(mock_device_modular))
    subscribe_request:merge(DoorLock.attributes.NumberOfWeekDaySchedulesSupportedPerUser:subscribe(mock_device_modular))
    subscribe_request:merge(DoorLock.attributes.NumberOfYearDaySchedulesSupportedPerUser:subscribe(mock_device_modular))
    subscribe_request:merge(cluster_base.subscribe(mock_device_modular, nil, DoorLockFeatureMapAttr.cluster, DoorLockFeatureMapAttr.ID))
    subscribe_request:merge(DoorLock.events.LockOperation:subscribe(mock_device_modular))
    subscribe_request:merge(DoorLock.events.DoorLockAlarm:subscribe(mock_device_modular))
    subscribe_request:merge(DoorLock.events.LockUserChange:subscribe(mock_device_modular))
    subscribe_request:merge(clusters.PowerSource.attributes.BatPercentRemaining:subscribe(mock_device_modular))
    subscribe_request:merge(clusters.PowerSource.attributes.AttributeList:subscribe(mock_device_modular))

    test.socket.matter:__expect_send({mock_device_modular.id, subscribe_request})
    test.socket.capability:__expect_send(
      mock_device_modular:generate_test_message("main", capabilities.lockAlarm.alarm.clear({state_change = true}))
    )
    test.socket.capability:__expect_send(
      mock_device_modular:generate_test_message("main", capabilities.lockAlarm.supportedAlarmValues({"unableToLockTheDoor"}, {visibility = {displayed = false}}))
    )
  end,
  {
    test_init = test_init_modular,
    min_api_version = 15
  }
)


local mock_nuki_smart_lock_ultra = test.mock_device.build_test_matter_device({
  profile = t_utils.get_profile_definition("lock-unlatch.yml"),
  manufacturer_info = {
    vendor_id = 0x135D,
    product_id = 0x00A1,
  },
  endpoints = {
    {
      endpoint_id = 0,
      clusters = {
        { cluster_id = clusters.BasicInformation.ID, cluster_type = "SERVER" },
      },
      device_types = {
        { device_type_id = 0x0016, device_type_revision = 1 } -- RootNode
      }
    },
    {
      endpoint_id = 1,
      clusters = {
        {
          cluster_id = DoorLock.ID,
          cluster_type = "SERVER",
          cluster_revision = 1,
          feature_map = 0x1000, -- UNBOLT
        },
        {
          cluster_id = clusters.PowerSource.ID,
          cluster_type = "SERVER",
          feature_map = 10
        },
      },
      device_types = {
        { device_type_id = 0x000A, device_type_revision = 1 } -- Door Lock
      }
    }
  }
})

local battery_support = {
  NO_BATTERY = "NO_BATTERY",
  BATTERY_LEVEL = "BATTERY_LEVEL",
  BATTERY_PERCENTAGE = "BATTERY_PERCENTAGE"
}

local profiling_data = {
  BATTERY_SUPPORT = "__BATTERY_SUPPORT",
}

test.register_coroutine_test(
  "Test Nuki Smart Lock Ultra profile change with user and pin supported",
  function()
    -- technically, since power source attributes must be read, this wouldn't be running via doConfigure, but this is straightforward.
    test.socket.device_lifecycle:__queue_receive({ mock_nuki_smart_lock_ultra.id, "doConfigure" })
    test.socket.capability:__expect_send(
      mock_nuki_smart_lock_ultra:generate_test_message("main", capabilities.lock.supportedLockValues({"locked", "unlocked", "unlatched", "not fully locked"}, {visibility = {displayed = false}}))
    )
    test.socket.capability:__expect_send(
      mock_nuki_smart_lock_ultra:generate_test_message("main", capabilities.lock.supportedLockCommands({"lock", "unlock", "unlatch"}, {visibility = {displayed = false}}))
    )
    mock_nuki_smart_lock_ultra:expect_metadata_update({ profile = "lock-modular-embedded-unlatch", optional_component_capabilities = {{"main", {"battery"}}}})
    mock_nuki_smart_lock_ultra:expect_metadata_update({ provisioning_state = "PROVISIONED" })
  end,
  {
    test_init = function()
      test.disable_startup_messages()
      test.mock_device.add_test_device(mock_nuki_smart_lock_ultra)
      mock_nuki_smart_lock_ultra:set_field(profiling_data.BATTERY_SUPPORT, battery_support.BATTERY_PERCENTAGE, {persist = true}) -- assume this has been set previously
    end,
    min_api_version = 15
  }
)

test.run_registered_tests()
