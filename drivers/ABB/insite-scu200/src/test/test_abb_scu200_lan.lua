-- Copyright 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

--- An SCU200 bridge with one output module, talking to a mock bridge over the LAN: the bridge's
--- REST API and its server-sent event stream. Covers the driver's JSON handling: decoding the
--- `valueChanged` events the bridge streams and encoding the control commands it posts.

-- These tests use the integration test framework's LAN support, new in lua_libs API version 23.
-- With older lua_libs, skip the file rather than fail loading it.
if require("version").api < 23 then return end

local test = require "integration_test"
local t_utils = require "integration_test.utils"
local connection_scenario = require "integration_test.connection_scenario"
local http = require "integration_test.connection_scenario_http"
local mock_devices_api = require "integration_test.mock_devices_api"
local capabilities = require "st.capabilities"

-- LAN driver tests run with test coroutine priority, which also turns on the hub's (native) JSON
-- behavior for st.json and fails a test if a handler error is caught and only logged.
test.set_test_coroutine_priority(true)
-- The driver polls the bridge and its devices every few minutes; end each test soon after its body.
test.set_post_body_time_budget(1)

local fields = require "fields"
local config = require "config"
local utils = require "utils"

local BRIDGE_IP = "192.168.1.50"
local BRIDGE_DNI = "11111111-2222-3333-4444-555555555555"
local OUTPUT_MODULE_UUID = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
local OUTPUT_MODULE_TYPE = utils.get_thing_exact_type(config.EDGE_CHILD_OUTPUT_MODULE_TYPE)

local OUTPUT_MODULE_INFO = {
  uuid = OUTPUT_MODULE_UUID,
  name = "Output Module",
  type = OUTPUT_MODULE_TYPE,
  properties = {},
}

local mock_bridge = test.mock_device.build_test_lan_device({
  label = "SCU200",
  profile = t_utils.get_profile_definition("bridge.yml"),
  device_network_id = BRIDGE_DNI,
})

local mock_output_module = test.mock_device.build_test_lan_device({
  label = "Output Module",
  profile = t_utils.get_profile_definition("output-module.yml"),
  parent_device_id = mock_bridge.id,
  parent_assigned_child_key = OUTPUT_MODULE_UUID,
})

local driver_under_test = nil

-- What an earlier discovery left in each device's persistent store.
test.add_test_env_setup_func(function(driver)
  driver_under_test = driver
  driver.datastore.__devices_store = driver.datastore.__devices_store or {}
  driver.datastore.__devices_store[mock_bridge.id] = {
    [fields.BRIDGE_IPV4] = BRIDGE_IP,
    [fields.DEVICE_TYPE] = fields.DEVICE_TYPE_BRIDGE,
  }
  driver.datastore.__devices_store[mock_output_module.id] = {
    [fields.PARENT_BRIDGE_DNI] = BRIDGE_DNI,
    [fields.THING_INFO] = OUTPUT_MODULE_INFO,
    [fields.DEVICE_TYPE] = fields.DEVICE_TYPE_THING,
  }
end)

local scenario = connection_scenario.new({ host = BRIDGE_IP, port = config.REST_API_PORT })
local rest = scenario:connection("rest", {
  matcher = http.matcher({ "GET", "POST" }, "^/devices"),
  ordering = "relaxed",
})
local sse = scenario:connection("sse", { matcher = http.matcher("POST", "^/events$") })

-- The bridge checks its connection by listing its devices, before and after opening the stream.
http.expect_request(rest, "GET", "/devices", {
  body = { devices = { OUTPUT_MODULE_INFO } },
  reusable = true,
})
-- The output module's state, read by its refreshes.
http.expect_request(rest, "GET", "/devices/" .. OUTPUT_MODULE_UUID, {
  body = { uuid = OUTPUT_MODULE_UUID, status = "online", values = { isClosed = 0 } },
  reusable = true,
})
-- The event stream: the driver opens it with a POST and the bridge answers with an open stream.
http.expect_request(sse, "POST", "/events", {
  status = 200,
  headers = {
    ["content-type"] = "text/event-stream",
    ["cache-control"] = "no-cache",
    ["connection"] = "keep-alive",
    ["transfer-encoding"] = "chunked",
  },
  reusable = true,
})

test.set_test_init_function(function()
  scenario:activate()
  -- The output module's init refreshes it on the bridge's thread, after a zero delay. (The driver's
  -- periodic polls get no timer, so they don't run.)
  test.timer.__create_and_queue_test_time_advance_timer(0, "oneshot")
  -- The bridge reports the output module open.
  test.socket.capability:__expect_send(
    mock_output_module:generate_test_message("main", capabilities.switch.switch.off())
  )
  test.mock_device.add_test_device(mock_bridge)
  test.mock_device.add_test_device(mock_output_module)
end)

--- Let the bridge connect its event stream and the output module read its state.
local function connect()
  test.wait_until(function()
    local device = driver_under_test:get_device_info(mock_output_module.id)
    return device:get_latest_state("main", capabilities.switch.ID, capabilities.switch.switch.NAME) == "off"
  end, { message = "the output module's first refresh" })
  test.wait_for_events()
  assert(mock_devices_api.__is_device_online(mock_bridge.id) == true,
    "expected the bridge to be marked online once its event stream opened")
  return scenario:get_connection("sse")
end

local function value_changed(data)
  return { event = "valueChanged" }, data
end

test.register_coroutine_test(
  "a valueChanged event from the bridge updates the output module",
  function()
    local sse_conn = connect()

    local opts, data = value_changed({
      uuid = OUTPUT_MODULE_UUID,
      attribute = { name = "isClosed", value = 1 },
    })
    http.queue_sse_event(sse_conn, data, opts)
    test.socket.capability:__expect_send(
      mock_output_module:generate_test_message("main", capabilities.switch.switch.on())
    )
    test.wait_for_events()
  end,
  { min_api_version = 23 }
)

test.register_coroutine_test(
  "a valueChanged event that isn't valid JSON is ignored, and later events still apply",
  function()
    local sse_conn = connect()

    http.queue_sse_event(sse_conn, '{"uuid": "' .. OUTPUT_MODULE_UUID .. '", ', { event = "valueChanged" })
    test.wait_for_events()

    local opts, data = value_changed({
      uuid = OUTPUT_MODULE_UUID,
      attribute = { name = "isClosed", value = 1 },
    })
    http.queue_sse_event(sse_conn, data, opts)
    test.socket.capability:__expect_send(
      mock_output_module:generate_test_message("main", capabilities.switch.switch.on())
    )
    test.wait_for_events()
  end,
  { min_api_version = 23 }
)

test.register_coroutine_test(
  "a deeply nested valueChanged event is rejected without crashing the driver",
  function()
    local sse_conn = connect()

    -- Nested past st.json's fixed depth limit, so decoding raises an error the driver catches.
    http.queue_sse_event(sse_conn, string.rep("[", 1000), { event = "valueChanged" })
    test.wait_for_events()

    local opts, data = value_changed({
      uuid = OUTPUT_MODULE_UUID,
      attribute = { name = "isClosed", value = 1 },
    })
    http.queue_sse_event(sse_conn, data, opts)
    test.socket.capability:__expect_send(
      mock_output_module:generate_test_message("main", capabilities.switch.switch.on())
    )
    test.wait_for_events()
  end,
  { min_api_version = 23 }
)

test.register_coroutine_test(
  "switching the output module on posts the command to the bridge as JSON",
  function()
    connect()

    http.expect_request_for_test(rest, "POST", "/devices/" .. OUTPUT_MODULE_UUID .. "/control", {
      request_json = { capability = "switch", command = "on" },
      body = {},
    })
    -- The driver posts the command from the bridge's thread, after a zero delay.
    test.timer.__create_and_queue_test_time_advance_timer(0, "oneshot")
    test.socket.capability:__queue_receive({
      mock_output_module.id,
      { capability = "switch", component = "main", command = "on", args = {} },
    })
    test.socket.capability:__expect_send(
      mock_output_module:generate_test_message("main", capabilities.switch.switch.on())
    )
    test.wait_for_events()
  end,
  { min_api_version = 23 }
)

test.register_coroutine_test(
  "switching the output module off posts the command to the bridge as JSON",
  function()
    connect()

    http.expect_request_for_test(rest, "POST", "/devices/" .. OUTPUT_MODULE_UUID .. "/control", {
      request_json = { capability = "switch", command = "off" },
      body = {},
    })
    -- The driver posts the command from the bridge's thread, after a zero delay.
    test.timer.__create_and_queue_test_time_advance_timer(0, "oneshot")
    test.socket.capability:__queue_receive({
      mock_output_module.id,
      { capability = "switch", component = "main", command = "off", args = {} },
    })
    test.socket.capability:__expect_send(
      mock_output_module:generate_test_message("main", capabilities.switch.switch.off())
    )
    test.wait_for_events()
  end,
  { min_api_version = 23 }
)

test.run_registered_tests()
