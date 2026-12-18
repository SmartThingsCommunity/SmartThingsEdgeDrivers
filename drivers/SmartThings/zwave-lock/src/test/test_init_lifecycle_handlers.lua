-- Copyright 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0
--
-- Integration tests for the lifecycle handlers defined in init.lua:
--   added (device_added), infoChanged (info_changed), init (LockLifecycle.init)
--
-- Removed: doConfigure tests — z-wave drivers have no doConfigure lifecycle event.
-- Removed: init SLGA_MIGRATED without lockCodes test — z-wave init sends no protocol
--          messages; there is no NumberOfPINUsersSupported read on init.

local test       = require "integration_test"
local t_utils    = require "integration_test.utils"
local capabilities = require "st.capabilities"
local zw         = require "st.zwave"
local constants  = require "lock_utils.constants"

--- @type st.zwave.CommandClass.DoorLock
local DoorLock   = (require "st.zwave.CommandClass.DoorLock")({ version = 1 })
--- @type st.zwave.CommandClass.Battery
local Battery    = (require "st.zwave.CommandClass.Battery")({ version = 1 })
--- @type st.zwave.CommandClass.UserCode
local UserCode   = (require "st.zwave.CommandClass.UserCode")({ version = 1 })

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

-- base-lock profile: lock + lockCodes + lockCredentials + lockUsers + battery
local mock_device_base = test.mock_device.build_test_zwave_device({
  profile         = t_utils.get_profile_definition("base-lock.yml"),
  zwave_endpoints = zwave_lock_endpoints,
})

-- Same profile but provisioning_state = "TYPED" (freshly fingerprinted)
local mock_device_typed = test.mock_device.build_test_zwave_device({
  profile             = t_utils.get_profile_definition("base-lock.yml"),
  zwave_endpoints     = zwave_lock_endpoints,
  _provisioning_state = "TYPED",
})

-- Schlage manufacturer (reports its own PIN length via configuration)
local mock_device_schlage = test.mock_device.build_test_zwave_device({
  profile             = t_utils.get_profile_definition("base-lock.yml"),
  zwave_endpoints     = zwave_lock_endpoints,
  zwave_manufacturer_id = 0x003B,
})

-- lock-battery profile: lock + battery only (no lockCodes / lockCredentials)
local mock_device_battery = test.mock_device.build_test_zwave_device({
  profile         = t_utils.get_profile_definition("lock-battery.yml"),
  zwave_endpoints = zwave_lock_endpoints,
})

local function make_test_init(device)
  return function()
    test.disable_startup_messages()
    test.mock_device.add_test_device(device)
  end
end


local function expect_default_pin_length(device)
  test.socket.capability:__expect_send(
    device:generate_test_message("main",
      capabilities.lockCredentials.minPinCodeLen(4, { visibility = { displayed = false } })))
  test.socket.capability:__expect_send(
    device:generate_test_message("main",
      capabilities.lockCredentials.maxPinCodeLen(10, { visibility = { displayed = false } })))
end

-- init reads the lock's capacity (UsersNumberGet) only while it has not been reported.
local function expect_capacity_read(device)
  test.socket.zwave:__expect_send(UserCode:UsersNumberGet({}):build_test_tx(device.id))
end

-- the lock reports how many users it supports
local function report_user_limit(device, limit)
  test.socket.zwave:__queue_receive({ device.id, UserCode:UsersNumberReport({ supported_users = limit }) })
  test.socket.capability:__expect_send(device:generate_test_message("main",
    capabilities.lockUsers.totalUsersSupported(limit, { state_change = true, visibility = { displayed = false } })))
  test.socket.capability:__expect_send(device:generate_test_message("main",
    capabilities.lockCredentials.pinUsersSupported(limit, { state_change = true, visibility = { displayed = false } })))
  test.wait_for_events()
end

-- ============================================================================
-- added (device_added)
-- ============================================================================

test.register_coroutine_test(
  "added: TYPED device with lockCodes emits migrated event, persists SLGA_MIGRATED, and injects refresh",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_device_typed.id, "added" })

    -- Migrated event emitted for TYPED+lockCodes device
    test.socket.capability:__expect_send(
      mock_device_typed:generate_test_message("main",
        capabilities.lockCodes.migrated(true, { visibility = { displayed = false } }))
    )
    -- inject_capability_command calls the refresh handler:
    -- DoorLock:OperationGet, Battery:Get, UserCode:UsersNumberGet (no cached values)
    test.socket.zwave:__expect_send(DoorLock:OperationGet({}):build_test_tx(mock_device_typed.id))
    test.socket.zwave:__expect_send(Battery:Get({}):build_test_tx(mock_device_typed.id))
    test.socket.zwave:__expect_send(UserCode:UsersNumberGet({}):build_test_tx(mock_device_typed.id))
    test.wait_for_events()

    assert(
      mock_device_typed:get_field(constants.DRIVER_STATE.SLGA_MIGRATED) == true,
      "SLGA_MIGRATED must be true after added fires for a TYPED device"
    )
  end,
  { test_init = make_test_init(mock_device_typed) }
)

test.register_coroutine_test(
  "added: non-TYPED (PROVISIONED) device with lockCodes does NOT emit migrated but still injects refresh",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_device_base.id, "added" })

    -- No migrated capability event expected
    test.socket.zwave:__expect_send(DoorLock:OperationGet({}):build_test_tx(mock_device_base.id))
    test.socket.zwave:__expect_send(Battery:Get({}):build_test_tx(mock_device_base.id))
    test.socket.zwave:__expect_send(UserCode:UsersNumberGet({}):build_test_tx(mock_device_base.id))
    test.wait_for_events()

    assert(
      mock_device_base:get_field(constants.DRIVER_STATE.SLGA_MIGRATED) ~= true,
      "SLGA_MIGRATED must NOT be set for a non-TYPED device"
    )
  end,
  { test_init = make_test_init(mock_device_base) }
)

test.register_coroutine_test(
  "added: device without lockCodes does NOT emit migrated event but still injects refresh",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_device_battery.id, "added" })

    -- No migrated event; lock-battery has no lockCredentials so no UsersNumberGet
    test.socket.zwave:__expect_send(DoorLock:OperationGet({}):build_test_tx(mock_device_battery.id))
    test.socket.zwave:__expect_send(Battery:Get({}):build_test_tx(mock_device_battery.id))
    test.wait_for_events()
  end,
  { test_init = make_test_init(mock_device_battery) }
)

-- ============================================================================
-- init (LockLifecycle.init)
-- ============================================================================

test.register_coroutine_test(
  "init: device with lockCodes and SLGA_MIGRATED=true emits migrated + supportedCredentials",
  function()
    mock_device_base:set_field(constants.DRIVER_STATE.SLGA_MIGRATED, true, { persist = true })

    test.socket.device_lifecycle:__queue_receive({ mock_device_base.id, "init" })
    test.socket.capability:__expect_send(
      mock_device_base:generate_test_message("main",
        capabilities.lockCodes.migrated(true, { visibility = { displayed = false } }))
    )
    test.socket.capability:__expect_send(
      mock_device_base:generate_test_message("main",
        capabilities.lockCredentials.supportedCredentials({ "pin" }, { visibility = { displayed = false } }))
    )
    expect_default_pin_length(mock_device_base)
    expect_capacity_read(mock_device_base)
    test.wait_for_events()
  end,
  { test_init = make_test_init(mock_device_base) }
)

test.register_coroutine_test(
  "init: syncs codes after a delay and persists the starting code index so the sync can resume after restart",
  function()
    mock_device_base:set_field(constants.DRIVER_STATE.SLGA_MIGRATED, true, { persist = true })

    test.timer.__create_and_queue_test_time_advance_timer(15, "oneshot")
    test.socket.device_lifecycle:__queue_receive({ mock_device_base.id, "init" })
    test.socket.capability:__expect_send(
      mock_device_base:generate_test_message("main",
        capabilities.lockCodes.migrated(true, { visibility = { displayed = false } })))
    test.socket.capability:__expect_send(
      mock_device_base:generate_test_message("main",
        capabilities.lockCredentials.supportedCredentials({ "pin" }, { visibility = { displayed = false } })))
    expect_default_pin_length(mock_device_base)
    expect_capacity_read(mock_device_base)
    test.wait_for_events()

    -- the sync is delayed so the number of supported users can be read first
    test.mock_time.advance_time(15)
    test.socket.zwave:__expect_send(UserCode:Get({ user_identifier = 1 }):build_test_tx(mock_device_base.id))
    test.wait_for_events()

    assert(mock_device_base.persistent_store[constants.SYNC.CODE_INDEX] == 1)
    assert(mock_device_base.transient_store[constants.SYNC.CODE_INDEX] == nil)
  end,
  { test_init = make_test_init(mock_device_base) }
)

test.register_coroutine_test(
  "init: device whose codes have already synced does not sync again",
  function()
    mock_device_base:set_field(constants.DRIVER_STATE.SLGA_MIGRATED, true, { persist = true })
    mock_device_base:set_field(constants.SYNC.CODES_SYNCED, constants.SYNC.CODES_SYNC_VERSION, { persist = true })

    test.timer.__create_and_queue_test_time_advance_timer(15, "oneshot")
    test.socket.device_lifecycle:__queue_receive({ mock_device_base.id, "init" })
    test.socket.capability:__expect_send(
      mock_device_base:generate_test_message("main",
        capabilities.lockCodes.migrated(true, { visibility = { displayed = false } })))
    test.socket.capability:__expect_send(
      mock_device_base:generate_test_message("main",
        capabilities.lockCredentials.supportedCredentials({ "pin" }, { visibility = { displayed = false } })))
    expect_default_pin_length(mock_device_base)
    expect_capacity_read(mock_device_base)
    test.wait_for_events()

    test.mock_time.advance_time(15)
    test.wait_for_events()
    mock_device_base:set_field(constants.SYNC.CODES_SYNCED, nil, { persist = true })
  end,
  { test_init = make_test_init(mock_device_base) }
)

test.register_coroutine_test(
  "init: device whose capacity has been reported does not read it again",
  function()
    mock_device_base:set_field(constants.DRIVER_STATE.SLGA_MIGRATED, true, { persist = true })
    report_user_limit(mock_device_base, 30)

    test.socket.device_lifecycle:__queue_receive({ mock_device_base.id, "init" })
    test.socket.capability:__expect_send(mock_device_base:generate_test_message("main",
      capabilities.lockCodes.migrated(true, { visibility = { displayed = false } })))
    test.socket.capability:__expect_send(mock_device_base:generate_test_message("main",
      capabilities.lockCredentials.supportedCredentials({ "pin" }, { visibility = { displayed = false } })))
    expect_default_pin_length(mock_device_base)
    -- no UsersNumberGet
    test.wait_for_events()
  end,
  { test_init = make_test_init(mock_device_base) }
)

test.register_coroutine_test(
  "init: device with lockCodes but SLGA_MIGRATED not set does nothing",
  function()
    -- SLGA_MIGRATED is not set; no events or z-wave sends expected
    test.socket.device_lifecycle:__queue_receive({ mock_device_base.id, "init" })
    test.wait_for_events()
  end,
  { test_init = make_test_init(mock_device_base) }
)

test.register_coroutine_test(
  "init: default PIN length is only emitted once",
  function()
    mock_device_base:set_field(constants.DRIVER_STATE.SLGA_MIGRATED, true, { persist = true })
    test.socket.device_lifecycle:__queue_receive({ mock_device_base.id, "init" })
    -- migrated emits
    test.socket.capability:__expect_send(mock_device_base:generate_test_message("main",
      capabilities.lockCodes.migrated(true, { visibility = { displayed = false } })))
    test.socket.capability:__expect_send(mock_device_base:generate_test_message("main",
      capabilities.lockCredentials.supportedCredentials({ "pin" }, { visibility = { displayed = false } })))
    expect_default_pin_length(mock_device_base)
    expect_capacity_read(mock_device_base)
    test.wait_for_events()
    -- second init: PIN lengths are now cached, so only the migrated events are re-emitted.
    -- the lock never answered UsersNumberGet, so its capacity is read again.
    test.socket.device_lifecycle:__queue_receive({ mock_device_base.id, "init" })
    test.socket.capability:__expect_send(mock_device_base:generate_test_message("main",
      capabilities.lockCodes.migrated(true, { visibility = { displayed = false } })))
    test.socket.capability:__expect_send(mock_device_base:generate_test_message("main",
      capabilities.lockCredentials.supportedCredentials({ "pin" }, { visibility = { displayed = false } })))
    expect_capacity_read(mock_device_base)
    test.wait_for_events()
  end,
  { test_init = make_test_init(mock_device_base) }
)

test.register_coroutine_test(
  "init: Schlage device also gets the default PIN length (the config report overrides it later)",
  function()
    mock_device_schlage:set_field(constants.DRIVER_STATE.SLGA_MIGRATED, true, { persist = true })
    test.socket.device_lifecycle:__queue_receive({ mock_device_schlage.id, "init" })
    test.socket.capability:__expect_send(mock_device_schlage:generate_test_message("main",
      capabilities.lockCodes.migrated(true, { visibility = { displayed = false } })))
    test.socket.capability:__expect_send(mock_device_schlage:generate_test_message("main",
      capabilities.lockCredentials.supportedCredentials({ "pin" }, { visibility = { displayed = false } })))
    expect_default_pin_length(mock_device_schlage)
    expect_capacity_read(mock_device_schlage)
    test.wait_for_events()
  end,
  { test_init = make_test_init(mock_device_schlage) }
)

test.register_coroutine_test(
  "init: lock-battery device (no lockCodes) does nothing regardless of SLGA_MIGRATED",
  function()
    mock_device_battery:set_field(constants.DRIVER_STATE.SLGA_MIGRATED, true, { persist = true })
    -- lock-battery has no lockCodes → if branch is false → no events, no z-wave sends
    test.socket.device_lifecycle:__queue_receive({ mock_device_battery.id, "init" })
    test.wait_for_events()
  end,
  { test_init = make_test_init(mock_device_battery) }
)

-- ============================================================================
-- driverSwitched (LockLifecycle.driver_switched)
-- ============================================================================

test.register_coroutine_test(
  "driver_switched: device with lockCodes and migrated=true persists SLGA_MIGRATED and updates metadata",
  function()
    test.socket.device_lifecycle:__queue_receive({ mock_device_typed.id, "added" })

    -- Migrated event emitted for TYPED+lockCodes device
    test.socket.capability:__expect_send(
      mock_device_typed:generate_test_message("main",
        capabilities.lockCodes.migrated(true, { visibility = { displayed = false } }))
    )
    -- inject_capability_command calls the refresh handler:
    -- DoorLock:OperationGet, Battery:Get, UserCode:UsersNumberGet (no cached values)
    test.socket.zwave:__expect_send(DoorLock:OperationGet({}):build_test_tx(mock_device_typed.id))
    test.socket.zwave:__expect_send(Battery:Get({}):build_test_tx(mock_device_typed.id))
    test.socket.zwave:__expect_send(UserCode:UsersNumberGet({}):build_test_tx(mock_device_typed.id))
    test.wait_for_events()

    -- driverSwitched occurs after added, so migrated=true is already set in the capability state cache
    test.socket.device_lifecycle:__queue_receive({ mock_device_typed.id, "driver_switched" })
    mock_device_typed:expect_metadata_update({ provisioning_state = "PROVISIONED" })
    test.wait_for_events()

    assert(mock_device_typed:get_field(constants.DRIVER_STATE.SLGA_MIGRATED) == true)
  end,
  { test_init = make_test_init(mock_device_typed) }
)

-- ============================================================================
test.run_registered_tests()
