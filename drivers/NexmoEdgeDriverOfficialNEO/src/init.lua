-- require st provided libraries
local capabilities = require "st.capabilities"
local Driver = require "st.driver"
local log = require "log"
-- local socket = require("socket")
local socket = require("cosock.socket")
local udp_client
local nexmoDriver

-- require custom handlers from driver package
--local command_handlers = require "command_handlers"
local discovery = require "discovery"
local settingsSend = false
local sensorSwap = false
local neoSwap = false
local UDPDebugMode = false

local controllerLabel = "A"

local controllerIP
local controllerPort
local hubIp
local hubPort

local networkSettingsGenerated = false

local deviceForPort = {}
-- NEO power controller outputs, indexed by output number (1..4).
-- Replaces the former deviceNeoOutput1..4 globals so that there is a single
-- code path per output and the four cannot drift out of sync.
local neoOutputs = {}
-- The most outputs any supported model has. Per-model counts are below.
local NEO_MAX_OUTPUTS = 4
-- How many power outputs each selectable NEO model has. The NEO620 is identical
-- to the NEO640 apart from having 2 outputs instead of 4, so both use the same
-- output profile and the same handlers; only the count differs.
local neoOutputCountForModel = {
  ["None"]    = 0,
  ["NEO620"]  = 2,
  ["NEO640"]  = 4,
}
-- All outputs share one profile: the output number comes from the device
-- network id rather than from which profile was used.
local NEO_OUTPUT_PROFILE = "NEOOutput.v1"

-- Seconds between successive dependent device deletions, see
-- delete_dependent_devices
local DEPENDENT_DELETE_INTERVAL = 0.5

local deviceController

local storedSettingPresenceMode = {}
local storedSettingPresenceChangeForTrigger = {}
local storedSettingPresenceRangeOfInterest = {}

local storedSettingAmbientMode = {}
local storedSettingAmbientChangeForTrigger = {}

local storedSettingNFCMode = {}

local nfcUID
local nfcNumber
local nfcLabel1
local nfcLabel2
local nfcLabel3


local callOnSchedule
local consecutiveMessageCounter = 0
local noComCounter = 0
local noResponseCounter = 0
local checkIfControllerAlive = false

local genericSensorNexmosphereOutputMode = capabilities["mode"]
local genericSensorNexmosphereRefresh = capabilities["refresh"]
local genericSensorNexmosphereSummary = capabilities["nexmosphere.summary"]
local presenceSensorNexmosphereChangeForTrigger = capabilities["nexmosphere.changeForTrigger"]
local presenceSensorNexmosphereDistanceZone = capabilities["nexmosphere.distanceZone"]
local presenceSensorNexmosphereAbsoluteDistance = capabilities["nexmosphere.absoluteDistance"]
local presenceSensorNexmosphereRangeOfInterest = capabilities["nexmosphere.rangeOfInterest"]
local genericSensorNexmosphereNumberAndStatus = capabilities["nexmosphere.numberAndStatus"]
local ambientLightSensorNexmosphereChangeForTrigger = capabilities["nexmosphere.lightChangeForTrigger"]
local ambientLightSensorNexmosphereLuxValue = capabilities["nexmosphere.luxValue"]
local ambientLightSensorNexmosphereLuxRange = capabilities["nexmosphere.luxRange"]
local tempHumiSensorNexmosphereTemperatureMeasurement = capabilities["temperatureMeasurement"]
local tempHumiSensorNexmosphereHumidityMeasurement = capabilities["relativeHumidityMeasurement"]
local nfcReaderNexmosphereUID = capabilities["nexmosphere.uid"]
local nfcReaderNexmosphereTagNumber = capabilities["nexmosphere.number"]
local nfcReaderNexmosphereLabel1 = capabilities["nexmosphere.label1"]
local nfcReaderNexmosphereLabel2 = capabilities["nexmosphere.label2"]
local nfcReaderNexmosphereLabel3 = capabilities["nexmosphere.label3"]
local neoPower = capabilities["powerMeter"]
local neoVoltage= capabilities["voltageMeasurement"]
local neoCurrent = capabilities["currentMeasurement"]
local neoSwitch = capabilities["switch"]
local neoConsumption = capabilities["powerConsumptionReport"]

local xtalk = {}
xtalk["001"] = capabilities["nexmosphere.xtalk001"]
xtalk["002"] = capabilities["nexmosphere.xtalk002"]
xtalk["003"] = capabilities["nexmosphere.xtalk003"]
xtalk["004"] = capabilities["nexmosphere.xtalk004"]
xtalk["005"] = capabilities["nexmosphere.xtalk005"]
xtalk["006"] = capabilities["nexmosphere.xtalk006"]
xtalk["007"] = capabilities["nexmosphere.xtalk007"]
xtalk["008"] = capabilities["nexmosphere.xtalk008"]
local hubPortSet = capabilities["nexmosphere.hubPort"]
local hubIPSet = capabilities["nexmosphere.hubIp"]
local neoSelect = capabilities["nexmosphere.neo"]
local connectionStatus = capabilities["nexmosphere.connectionStatus"]
local supportedDevices = {"None", "Presence", "Temperature", "NFC", "Lidar", "RFID", "Ambient light"}
local supportedNeoDevices = {"None", "NEO620", "NEO640"}
-- A NEO controller has 4 X-talk interfaces, not 8, so ports 005-008 do not
-- physically exist on one. Their selectors are then restricted to None, which
-- is the only value in supportedDevices that creates nothing.
local supportedDevicesNone = {"None"}
local NEO_XTALK_PORTS = 4

local supportedModesForPresence = {"Absolute distance", "Distance zones"}
local supportedModesForAmbient = {"Lux value", "Lux range"}
local supportedModesForLidar = {"Single Detection", "Multi Detection"}
local supportedModesForNFC = {"UID", "Number", "Label 1", "Label 2", "Label 3", "UID, Number and Label 1", "Label 1, 2 and 3"}

local lastNeoEnergyConsumptionWh = {0,0,0,0,0}

local initiateSensors
local startUDPCommunication
local handle_udp_read_loop
local handler_xtalk
local handler_switch_off
local handler_switch_on
local set_Mode_handler
local set_Change_handler_presence
local set_Change_handler_ambient
local set_Range_handler_presence
local refresh_handler

local function stable_delay()
  --socket.sleep(0.2)
end

-- Format a sensor reading for display on a device tile.
--
-- The controller sends readings zero padded to a fixed width, "Av=000168" or
-- "Dv=005", and concatenating that raw string straight into the summary text
-- puts "000168 lux" on the tile instead of "168 lux".
local function display_number(value)
  local n = tonumber(value)
  if n == nil then return tostring(value) end
  if n % 1 == 0 then return string.format("%d", n) end
  return tostring(n)
end

-- Emit an event on the controller device, but only if it still exists.
-- After the controller is deleted in the app, `deviceController` still holds a
-- reference to the deleted device, and emitting on it raises an error inside
-- the scheduled read loop, which takes the driver down.
local function controller_emit(event)
  if deviceController == nil then return false end
  deviceController:emit_event(event)
  stable_delay()
  return true
end

-- Read an attribute from the controller device, nil safe.
local function controller_latest_state(capability_id, attribute, default_value)
  if deviceController == nil then return default_value end
  return deviceController:get_latest_state("main", capability_id, attribute,
                                           default_value, default_value)
end

-----------------------------------------------------------------
-- NEO power controller output helpers
-----------------------------------------------------------------
-- Derive the output number from the device network id rather than from
-- tostring(device): the DNI is stable, the label is not.
-- Returns nil for any device that is not a NEO output.
local function neo_output_index(device)
  if device == nil or device.device_network_id == nil then return nil end
  local n = string.match(device.device_network_id, "NEO Output (%d+)")
  if n == nil then return nil end
  n = tonumber(n)
  if n < 1 or n > NEO_MAX_OUTPUTS then return nil end
  return n
end

-- Publish a starting value for an attribute only if it does not have one yet.
-- Emitting unconditionally is what caused the switch state to go stale: this
-- function runs twice per device (once from `added`, once from `init`) and the
-- reply to the first OUTPUTnSTATUS? can arrive between the two runs, so an
-- unconditional default on the second run overwrites the real state.
local function emit_if_unset(device, capability, attribute, event)
  if device:get_latest_state("main", capability.ID, attribute) == nil then
    device:emit_event(event)
    stable_delay()
    return true
  end
  return false
end

-- Ask the controller for the current state of one output.
local function query_neo_output_status(n)
  if udp_client == nil then return end
  udp_client:sendto("P000B[OUTPUT" .. n .. "STATUS?]", controllerIP, controllerPort)
  log.info("P000B[OUTPUT" .. n .. "STATUS?] request send to NEO power controller")
end

-- Re-request everything for one output. Used by the refresh capability so a
-- state mismatch can be resolved from the app without restarting the driver.
local function refresh_neo_output(n)
  if udp_client == nil then
    log.warn("no UDP connection; cannot refresh NEO output " .. n)
    return
  end
  for _, request in ipairs({"STATUS?", "POWER?", "VOLTAGE?", "CURRENT?", "USAGE?"}) do
    udp_client:sendto("P000B[OUTPUT" .. n .. request .. "]", controllerIP, controllerPort)
    log.info("P000B[OUTPUT" .. n .. request .. "] request send to NEO power controller")
    socket.sleep(0.3)
  end
end

-- Bind a NEO output device and publish its initial state.
-- Called from both `added` and `init`, so the binding survives a hub reboot
-- or a driver restart. Returns true if the device was a NEO output.
local function initiateNeoOutput(driver, device)
  local n = neo_output_index(device)
  if n == nil then return false end

  -- Seed any attribute that has no value yet, so the tile always renders with
  -- a toggle. Done BEFORE the device is bound, so that an inbound status
  -- message cannot be overwritten by a default value.
  emit_if_unset(device, neoSwitch, "switch", neoSwitch.switch("off"))
  emit_if_unset(device, neoPower, "power", neoPower.power(0))
  emit_if_unset(device, neoVoltage, "voltage", neoVoltage.voltage(230))
  emit_if_unset(device, neoCurrent, "current", neoCurrent.current(0))
  if emit_if_unset(device, neoConsumption, "powerConsumption",
                   neoConsumption.powerConsumption({energy = 0, deltaEnergy = 0})) then
    -- Only reset the delta baseline when there was no reading to preserve
    lastNeoEnergyConsumptionWh[n] = 0
  end

  neoOutputs[n] = device
  log.info("NEO output " .. n .. " bound to " .. tostring(device.device_network_id))

  -- Then ask the controller for the real state
  if udp_client ~= nil then
    query_neo_output_status(n)
    socket.sleep(0.5)
    if n == 1 then
      udp_client:sendto("P000B[AUTOSEND=OUTPUTS:ALL:0010]", controllerIP, controllerPort)
      log.info("P000B[AUTOSEND=OUTPUTS:ALL:0010] request send to NEO power controller")
      socket.sleep(0.5)
      udp_client:sendto("P000B[AUTOSEND=OUTPUTS:USAGE:0900]", controllerIP, controllerPort)
      log.info("P000B[AUTOSEND=OUTPUTS:USAGE:0900] request send to NEO power controller")
    end
    device:online()

    -- UDP is unreliable and this is a broadcast-capable link, so a status
    -- request or its reply can simply be lost. Ask once more shortly after.
    if driver ~= nil then
      driver:call_with_delay(6, function()
        if neoOutputs[n] ~= nil then
          query_neo_output_status(n)
        end
      end, "neo_status_recheck_" .. n)
    end
  end

  return true
end

-- Unbind a single output when it is removed. Returns true if the device was a
-- NEO output. Only resets the controller's NEO selector once all outputs gone.
local function removeNeoOutput(device)
  local n = neo_output_index(device)
  if n == nil then return false end

  neoOutputs[n] = nil
  lastNeoEnergyConsumptionWh[n] = 0
  log.info("NEO output " .. n .. " unbound")

  local any_left = false
  for i = 1, NEO_MAX_OUTPUTS do
    if neoOutputs[i] ~= nil then any_left = true end
  end

  if any_left == false and neoSwap == false and deviceController ~= nil then
    controller_emit(neoSelect.device("None"))
    stable_delay()
  end
  return true
end

local function neo_outputs_offline()
  for i = 1, NEO_MAX_OUTPUTS do
    if neoOutputs[i] ~= nil then
      neoOutputs[i]:offline()
    end
  end
end

-- query_status: when true, also ask the controller for each output's state and
-- re-arm the autosend reporting. Pass false in UDP debug mode.
local function neo_outputs_online(query_status)
  for i = 1, NEO_MAX_OUTPUTS do
    if neoOutputs[i] ~= nil then
      neoOutputs[i]:online()
      stable_delay()
      if query_status and udp_client ~= nil then
        udp_client:sendto("P000B[OUTPUT" .. i .. "STATUS?]", controllerIP, controllerPort)
        log.info("P000B[OUTPUT" .. i .. "STATUS?] request send to NEO power controller")
        socket.sleep(0.5)
      end
    end
  end

  if query_status and neoOutputs[1] ~= nil and udp_client ~= nil then
    udp_client:sendto("P000B[AUTOSEND=OUTPUTS:ALL:0010]", controllerIP, controllerPort)
    log.info("P000B[AUTOSEND=OUTPUTS:ALL:0010] request send to NEO power controller")
    socket.sleep(0.5)
    udp_client:sendto("P000B[AUTOSEND=OUTPUTS:USAGE:0900]", controllerIP, controllerPort)
    log.info("P000B[AUTOSEND=OUTPUTS:USAGE:0900] request send to NEO power controller")
  end
end

-- Reconcile the devices that exist against the number of outputs the selected
-- model has. This is the single path for every transition:
--   None   -> NEO620   creates outputs 1-2
--   None   -> NEO640   creates outputs 1-4
--   NEO620 -> NEO640   creates outputs 3-4, leaves 1-2 alone
--   NEO640 -> NEO620   deletes outputs 3-4, leaves 1-2 alone
--   either -> None     deletes everything
-- Outputs that exist in both models are deliberately left untouched, so their
-- history, name, room assignment and automations survive a model change.
local function sync_neo_outputs(driver, desired_count)
  local deleted = 0

  -- Remove any output the selected model does not have
  for i = desired_count + 1, NEO_MAX_OUTPUTS do
    if neoOutputs[i] ~= nil then
      log.info("trying to delete NEO output " .. i .. " (" .. neoOutputs[i].id .. ")")
      driver:try_delete_device(neoOutputs[i].id)
      deleted = deleted + 1
    end
  end

  -- Create the outputs that are missing. Staggered, because several
  -- try_create_device calls in one tick get throttled by the platform, and a
  -- create must not overtake a pending delete for the same device network id
  -- when switching models back and forth.
  local base_delay = 0
  if deleted > 0 then base_delay = 4 end

  local slot = 0
  for i = 1, desired_count do
    if neoOutputs[i] == nil then
      local index = i
      driver:call_with_delay(base_delay + slot * 2, function()
        local metadata = {
          type = "LAN",
          device_network_id = controllerLabel .. " NEO Output " .. index,
          label = controllerLabel .. " NEO Output " .. index,
          profile = NEO_OUTPUT_PROFILE,
          manufacturer = "Nexmosphere",
          model = "v1",
          vendor_provided_label = nil
        }
        log.info("Creating " .. metadata.device_network_id .. " with profile " .. metadata.profile)
        driver:try_create_device(metadata)
      end, "create_neo_output_" .. index)
      slot = slot + 1
    end
  end

  log.info("NEO sync: target " .. desired_count .. " outputs, deleted " .. deleted .. ", creating " .. slot)
end

-- Is this controller a NEO, according to the current NEO selection? Covers
-- both auto-detection and a manual choice, since either means the hardware
-- has only 4 X-talk interfaces.
local function controller_is_neo()
  if deviceController == nil then return false end
  local selected = deviceController:get_latest_state("main", neoSelect.ID, "device", "None", "None")
  local count = neoOutputCountForModel[selected]
  return count ~= nil and count > 0
end

-- Offer the full sensor list on the X-talk ports the controller actually has,
-- and only None on the ones it does not. Called whenever the NEO selection
-- changes and on init, so the selectors always match the hardware.
local function apply_xtalk_availability()
  if deviceController == nil then return end
  local is_neo = controller_is_neo()

  for i = 1, 8 do
    local xtalkport = tostring("00" ..i)
    if i <= NEO_XTALK_PORTS or not is_neo then
      controller_emit(xtalk[xtalkport].supportedDevices(supportedDevices))
    else
      controller_emit(xtalk[xtalkport].supportedDevices(supportedDevicesNone))
    end
  end

  log.info("X-talk ports 5-8 are " .. (is_neo and "unavailable (NEO controller)" or "available"))
end

-- Ask the controller which model it is. Only the NEO 600 series has on-board
-- network connectivity, so over UDP the only answers that can carry switchable
-- power outputs are NEO620 and NEO640. A non-NEO Nexmosphere controller does
-- not answer this at all, which is the signal that there are no power outputs.
local function request_neo_model()
  if udp_client == nil then return end
  udp_client:sendto("S000B[MODEL?]", controllerIP, controllerPort)
  log.info("S000B[MODEL?] request send to Nexmosphere controller")
end

-- Handle a model reply and, when the model has changed since the last
-- detection, reflect it in the NEO selection and create or remove the matching
-- output devices. Returns true when the message was a model reply.
--
-- The comparison is against the last DETECTED model, not against the current
-- selection, so that a user who deliberately sets the selection to None is not
-- overridden every time the controller reports in. A genuine hardware change
-- (NEO620 swapped for a NEO640) does change the detected model and does sync.
local function handle_neo_model_reply(data)
  if data == nil then return false end

  local model = string.match(data, "S000B%[MODEL=(%w+)%]")
  if model == nil then return false end

  log.info("Nexmosphere controller reports model " .. model)

  local previously_detected
  if deviceController ~= nil then
    previously_detected = deviceController:get_field("detected_neo_model")
  end

  if previously_detected == model then
    log.debug("model unchanged since last detection, leaving the NEO selection as it is")
    return true
  end

  if deviceController ~= nil then
    deviceController:set_field("detected_neo_model", model, {persist = true})
  end

  local desired_count = neoOutputCountForModel[model]
  if desired_count == nil then
    -- NEO540/520/340/320 have no network interface, so should never reach us
    -- over UDP; anything else is a model this driver does not map to outputs.
    log.warn("model " .. model .. " is not a NEO with UDP controllable outputs, "
             .. "leaving the NEO selection unchanged")
    return true
  end

  log.info("Auto-detected " .. model .. ", syncing to " .. desired_count .. " power outputs")

  if deviceController ~= nil then
    -- Only values present in supportedNeoDevices may be emitted
    controller_emit(neoSelect.device(model))
    stable_delay()
  end

  sync_neo_outputs(nexmoDriver, desired_count)
  -- A NEO has only 4 X-talk interfaces, so 005-008 must not offer sensors
  apply_xtalk_availability()
  return true
end

-- Send an on/off command for the output that owns this device.
-- state is the literal "ON" or "OFF" used in the X-talk command.
local function neo_switch_set(device, state)
  local n = neo_output_index(device)
  if n == nil then
    log.warn("switch command from unexpected device: " .. tostring(device.device_network_id))
    return
  end
  if udp_client == nil then
    log.warn("no UDP connection; cannot switch NEO output " .. n)
    return
  end

  local cmd = "P000B[OUTPUT" .. n .. "=" .. state .. "]"
  udp_client:sendto(cmd, controllerIP, controllerPort)
  log.info("Send command " .. cmd .. " for NEO output " .. n)

  -- Optimistic update; the controller's autosend confirms it shortly after
  device:emit_event(neoSwitch.switch(state == "ON" and "on" or "off", {state_change = true}))
end

-- Handle one incoming NEO output message. Returns true when the message was
-- recognised as a NEO output message, whether or not a device was bound.
-- All device access is nil guarded so a message for a not-yet-bound output
-- cannot throw inside the UDP read loop.
local function handle_neo_output_message(data)
  if data == nil then return false end

  local n = string.match(data, "OUTPUT(%d+)")
  if n == nil then return false end
  n = tonumber(n)
  if n < 1 or n > NEO_MAX_OUTPUTS then return false end

  local device = neoOutputs[n]

  if string.find(data, "OUTPUT" .. n .. "POWER=") then
    if device == nil then log.debug("NEO message for output " .. n .. ", which has no device (expected on a NEO620 for outputs 3-4)") return true end
    local value = tonumber(string.match(data, "POWER=([%-%d%.]+)"))
    if value ~= nil then
      device:emit_event(neoPower.power(value))
    end
    return true

  elseif string.find(data, "OUTPUT" .. n .. "VOLTAGE=") then
    if device == nil then log.debug("NEO message for output " .. n .. ", which has no device (expected on a NEO620 for outputs 3-4)") return true end
    local value = tonumber(string.match(data, "VOLTAGE=([%-%d%.]+)"))
    if value ~= nil then
      device:emit_event(neoVoltage.voltage(value))
    end
    return true

  elseif string.find(data, "OUTPUT" .. n .. "CURRENT=") then
    if device == nil then log.debug("NEO message for output " .. n .. ", which has no device (expected on a NEO620 for outputs 3-4)") return true end
    local value = tonumber(string.match(data, "CURRENT=([%-%d%.]+)"))
    if value ~= nil then
      device:emit_event(neoCurrent.current(value))
    end
    return true

  elseif string.find(data, "OUTPUT" .. n .. "USAGE=") then
    if device == nil then log.debug("NEO message for output " .. n .. ", which has no device (expected on a NEO620 for outputs 3-4)") return true end
    -- The NEO reports usage in kWh: P000B[OUTPUTXUSAGE=UUUUU.UUU], range
    -- 00000.000 - 99999.999 kWh. SmartThings powerConsumptionReport expects
    -- energy in Wh, so multiply by 1000. The original code divided by 1000,
    -- which was wrong by a factor of a million.
    local neoValuekWh = tonumber(string.match(data, "USAGE=([%-%d%.]+)"))
    if neoValuekWh ~= nil then
      local neoValueWh = neoValuekWh * 1000
      -- deltaEnergy is the increase since the last report. The original
      -- computed `last - new`, which goes negative as consumption rises.
      local neoDeltaEnergy = neoValueWh - (lastNeoEnergyConsumptionWh[n] or 0)
      if neoDeltaEnergy < 0 then neoDeltaEnergy = 0 end   -- usage counter reset
      lastNeoEnergyConsumptionWh[n] = neoValueWh
      device:emit_event(neoConsumption.powerConsumption({energy = neoValueWh, deltaEnergy = neoDeltaEnergy}))
    end
    return true

  elseif string.find(data, "OUTPUT" .. n .. "=ON") then
    if device == nil then log.debug("NEO message for output " .. n .. ", which has no device (expected on a NEO620 for outputs 3-4)") return true end
    device:emit_event(neoSwitch.switch("on"))
    return true

  elseif string.find(data, "OUTPUT" .. n .. "=OFF") then
    if device == nil then log.debug("NEO message for output " .. n .. ", which has no device (expected on a NEO620 for outputs 3-4)") return true end
    device:emit_event(neoSwitch.switch("off"))
    return true
  end

  return false
end

-----------------------------------------------------------------
-- local functions
-----------------------------------------------------------------
-- this is called once a device is added by the cloud and synchronized down to the hub
local function device_added(driver, device)
  log.info("[" .. device.id .. "] Adding new Nexmosphere device")

  -- set default values for Controller parameters
  if string.find(tostring(device), "controller") then
    for i = 1, 8 do
      local xtalkport = tostring("00" ..i)
      device:emit_event(xtalk[xtalkport].supportedDevices(supportedDevices))
      stable_delay()
      device:emit_event(xtalk[xtalkport].device("None"))
      stable_delay()
    end
    device:emit_event(neoSelect.supportedNeoDevices(supportedNeoDevices))
    stable_delay()
    device:emit_event(neoSelect.device("None"))
    stable_delay()
    device:emit_event(hubIPSet.hubip("0.0.0.0"))
    stable_delay()
    device:emit_event(hubPortSet.hubport("00000"))
    stable_delay()
    device:emit_event(connectionStatus.UDP("Unconnected"))
    stable_delay()

    controllerIP = device.preferences.controllerIP
    controllerPort =  tonumber(device.preferences.controllerPort)

    deviceController = device
  end

-- bookeeping of sensor device to xtalkport mapping when a a sensor device is added
  local xtalkport
  if string.find(device.device_network_id, controllerLabel .."%[(.-)%]", 0, false) then
    log.info("device.device_network_id is " ..device.device_network_id)
    local i, j = string.find(device.device_network_id, controllerLabel .."%[(.-)%]", 0, false)
    xtalkport = string.sub(device.device_network_id, i+2, j-1)
    --Check if X-talk port was set already set to another device, if so, remove old device
    if deviceForPort[xtalkport] ~= nil then 
      sensorSwap = true
      log.info("trying to delete device " ..deviceForPort[xtalkport].id)
      driver:try_delete_device(deviceForPort[xtalkport].id)
    end
    deviceForPort[xtalkport] = device
    log.info("deviceForPort " ..xtalkport.. " is " ..tostring(deviceForPort[xtalkport]))
  end

  log.info(device)

  -- set a default or queried state for each capability attribute
  -- also, send default settings, but only if UDP connection is already established
  if string.find(tostring(device), "Presence") then
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereOutputMode.supportedModes(supportedModesForPresence))
    stable_delay()
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("0 cm, zone XX")) -- Default summary for Presence sensor
    stable_delay()
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereOutputMode.mode("Distance zones")) -- Default output mode for Presence sensor
    stable_delay()
    deviceForPort[xtalkport]:emit_event(presenceSensorNexmosphereDistanceZone.distanceZone("XX")) -- Default distance zone
    stable_delay()
    deviceForPort[xtalkport]:emit_event(presenceSensorNexmosphereAbsoluteDistance.absoluteDistance(0)) -- Default absolute value
    stable_delay()
    deviceForPort[xtalkport]:emit_event(presenceSensorNexmosphereChangeForTrigger.change({value = 10, unit = "cm"})) -- Default Change for trigger in cm
    stable_delay()
    deviceForPort[xtalkport]:emit_event(presenceSensorNexmosphereRangeOfInterest.range(170)) -- Default Range of interest
    stable_delay()
    if udp_client ~= nil then
      udp_client:sendto("X" .. xtalkport .. "B[ZONE?]", controllerIP, controllerPort)
      log.info("X" .. xtalkport .. "B[TEMP?] request send to UDP controller")
      socket.sleep(0.5)
    end

  elseif string.find(tostring(device), "RFID") then
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereNumberAndStatus.status("lifted")) -- Default RFID status
    stable_delay()
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereNumberAndStatus.number(0)) -- Default RFID Tag number
    stable_delay()

  elseif string.find(tostring(device), "Ambient") then
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereOutputMode.supportedModes(supportedModesForAmbient))
    stable_delay()
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("0 lux, range 0")) -- Default summary for Presence sensor
    stable_delay()
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereOutputMode.mode("Lux value")) -- Default output mode for Ambient light sensor
    stable_delay()
    deviceForPort[xtalkport]:emit_event(ambientLightSensorNexmosphereLuxValue.luxValue(0)) -- Default Lux Value
    stable_delay()
    deviceForPort[xtalkport]:emit_event(ambientLightSensorNexmosphereLuxRange.luxRange(0)) -- Default Lux Range
    stable_delay()
    deviceForPort[xtalkport]:emit_event(ambientLightSensorNexmosphereChangeForTrigger.change({value = 20, unit = "%"})) -- Default Change for trigger in %
    stable_delay()
    if udp_client ~= nil then
      udp_client:sendto("X" .. xtalkport .. "S[4:2]", controllerIP, controllerPort)
      log.info("X" .. xtalkport .. "S[4:2] setting send to UDP controller")
      socket.sleep(0.5)
      udp_client:sendto("X" .. xtalkport .. "S[5:20]", controllerIP, controllerPort)
      log.info("X" .. xtalkport .. "S[5:10] setting send to UDP controller")
      socket.sleep(0.5)
      udp_client:sendto("X" .. xtalkport .. "B[LUX?]", controllerIP, controllerPort)
      log.info("X" .. xtalkport .. "B[LUX?] request send to UDP controller")
      socket.sleep(0.5)
    end

  elseif string.find(tostring(device), "Temperature") then
    deviceForPort[xtalkport]:emit_event(tempHumiSensorNexmosphereTemperatureMeasurement.temperature({value = 0.0, unit = "C"})) -- Default temperature
    stable_delay()
    deviceForPort[xtalkport]:emit_event(tempHumiSensorNexmosphereHumidityMeasurement.humidity({value = 0.0, unit = "%"})) -- Default humidity level
    stable_delay()
    if udp_client ~= nil then
      udp_client:sendto("X" .. xtalkport .. "S[4:3]", controllerIP, controllerPort)
      log.info("X" .. xtalkport .. "S[4:3] setting send to UDP controller")
      socket.sleep(0.5)
      udp_client:sendto("X" .. xtalkport .. "S[5:3]", controllerIP, controllerPort)
      log.info("X" .. xtalkport .. "S[5:3] setting send to UDP controller")
      socket.sleep(0.5)
      udp_client:sendto("X" .. xtalkport .. "B[TEMP?]", controllerIP, controllerPort)
      log.info("X" .. xtalkport .. "B[TEMP?] request send to UDP controller")
      socket.sleep(0.5)
      udp_client:sendto("X" .. xtalkport .. "B[HUMI?]", controllerIP, controllerPort)
      log.info("X" .. xtalkport .. "B[HUMI?] request send to UDP controller")
      socket.sleep(0.5)
    end

  elseif string.find(tostring(device), "NFC") then
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereOutputMode.supportedModes(supportedModesForNFC))
    stable_delay()
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereOutputMode.mode("UID")) -- Default output mode for Presence sensor
    stable_delay()
    deviceForPort[xtalkport]:emit_event(nfcReaderNexmosphereUID.UID("XXXXXXXXXXXXXX")) -- Default UID
    stable_delay()
    deviceForPort[xtalkport]:emit_event(nfcReaderNexmosphereTagNumber.number(0)) -- Default TagNumber
    stable_delay()
    deviceForPort[xtalkport]:emit_event(nfcReaderNexmosphereLabel1.text("-")) -- Default label 1
    stable_delay()
    deviceForPort[xtalkport]:emit_event(nfcReaderNexmosphereLabel2.text("-")) -- Default label 2
    stable_delay()
    deviceForPort[xtalkport]:emit_event(nfcReaderNexmosphereLabel3.text("-")) -- Default label 3
    stable_delay()
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("-"))
    stable_delay()
    if udp_client ~= nil then
      udp_client:sendto("X" .. xtalkport .. "S[10:1]", controllerIP, controllerPort)
      log.info("X" .. xtalkport .. "S[10:1] setting send to UDP controller")
      socket.sleep(0.5)
      udp_client:sendto("X" .. xtalkport .. "S[19:2]", controllerIP, controllerPort)
      log.info("X" .. xtalkport .. "S[19:2] setting send to UDP controller")
      socket.sleep(0.5)
    end

  elseif string.find(tostring(device), "Lidar") then
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereOutputMode.supportedModes(supportedModesForLidar))
    stable_delay()
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereOutputMode.mode("Single Detection")) -- Default output mode for Lidar sensor
    stable_delay()
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereNumberAndStatus.status("exit")) -- Default Zone status
    stable_delay()
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereNumberAndStatus.number(0)) -- Default Zone number
    stable_delay()
    if udp_client ~= nil then
      udp_client:sendto("X" .. xtalkport .. "S[4:1]", controllerIP, controllerPort)
      log.info("X" .. xtalkport .. "S[4:1] setting send to UDP controller")
      socket.sleep(0.5)
    end
  end


  -- NEO power controller outputs: bind the device and publish initial state.
  -- One code path for all four outputs; the index comes from the DNI.
  initiateNeoOutput(driver, device)
end


local CONTROLLER_DNI = "XC101U_1_A"

local function is_controller_device(device)
  if device == nil then return false end
  if device.device_network_id == CONTROLLER_DNI then return true end
  return string.find(tostring(device), "controller") ~= nil
end

-- Stop UDP communication when the controller device is deleted, so the
-- scheduled read loop does not keep running against a deleted device.
local function stopUDPCommunication()
  log.info("*** Controller removed, stopping UDP communication ***")

  if callOnSchedule ~= nil then
    nexmoDriver:cancel_timer(callOnSchedule)
    callOnSchedule = nil
  end

  settingsSend = false
  checkIfControllerAlive = false
  networkSettingsGenerated = false
  deviceController = nil

  for i = 1, 8 do
    local portNumber = tostring("00" ..i)
    if deviceForPort[portNumber] ~= nil then
      deviceForPort[portNumber]:offline()
      stable_delay()
    end
  end
  neo_outputs_offline()
end

-- Every sensor and NEO output exists only to be reached through the
-- controller, so deleting the controller has to take them with it. Left
-- behind they are orphans: visible in the app, impossible to contact, and
-- they block their own device network ids from being reused.
--
-- SmartThings does not cascade this for us because these devices are created
-- as independent devices rather than as children of the controller: no
-- parent_device_id is set in the metadata passed to try_create_device.
local function delete_dependent_devices(driver, removed_controller)
  -- Collect first, then delete, so the list is not being mutated while it is
  -- walked.
  local doomed = {}
  for _, dependent in ipairs(driver:get_devices()) do
    local is_the_controller = is_controller_device(dependent)
      or (removed_controller ~= nil and dependent.id == removed_controller.id)
    if not is_the_controller then
      table.insert(doomed, dependent)
    end
  end

  log.info("*** Controller removed, deleting " .. #doomed .. " dependent devices ***")

  -- Spread the deletions out. Firing a dozen try_delete_device calls inside
  -- the same tick gets throttled by the platform and the last few are simply
  -- dropped, leaving orphans behind. The device id is captured rather than the
  -- device object, since the object may be stale by the time this runs.
  for i, dependent in ipairs(doomed) do
    local doomed_id = dependent.id
    local doomed_dni = tostring(dependent.device_network_id)
    driver:call_with_delay((i - 1) * DEPENDENT_DELETE_INTERVAL, function()
      log.info("deleting dependent device " .. doomed_dni)
      driver:try_delete_device(doomed_id)
    end, "delete_dependent_" .. i)
  end
end

local function device_removed(driver, device)
  log.info("Removing "..device.device_network_id)

  if is_controller_device(device) then
    stopUDPCommunication()
    delete_dependent_devices(driver, device)
    return
  end
  
  -- bookeeping of sensor device to xtalkport mapping when a a sensor device is added
  local xtalkport
  if string.find(device.device_network_id, controllerLabel .."%[(.-)%]", 0, false) then
    local i, j = string.find(device.device_network_id, controllerLabel .."%[(.-)%]", 0, false)
    xtalkport = string.sub(device.device_network_id, i+2, j-1)
    if sensorSwap == false then
      deviceForPort[xtalkport] = nil
      if deviceController ~= nil then
        controller_emit(xtalk[xtalkport].device("None"))
        stable_delay()
      end
    end
    log.info("deviceForPort " ..xtalkport.. " is " ..tostring(deviceForPort[xtalkport]))
  end
  sensorSwap = false

  -- Unbind the NEO output that was removed. The controller's NEO selector is
  -- reset to "None" only once every output is gone (see removeNeoOutput), so
  -- dropping outputs 3-4 on a NEO640 -> NEO620 switch leaves the selector be.
  removeNeoOutput(device)
  neoSwap = false

end


-- this is called both when a device is added (but after `added`) and after a hub reboots.
local function device_init(driver, device)

  log.info("device init " .. device.device_network_id)

  -- NEO outputs first. This MUST stay outside initiateSensors: that function
  -- nests everything inside a check for the "A[001]" X-talk DNI pattern, which
  -- a NEO output DNI never matches, so the NEO branches there never ran.
  if initiateNeoOutput(driver, device) then
    return
  end

  -- After hub reboots, check if Nexmosphere Controller device has been added
  if string.find(tostring(device), "controller") then
    controllerIP = device.preferences.controllerIP
    controllerPort =  tonumber(device.preferences.controllerPort)
    deviceController = device
    -- after hub reboots, check if the IP has been configured
    -- if yes, autostart UDP communication
    if controllerIP ~= "0.0.0.0" then 
      startUDPCommunication()
    else
      -- Deleting and re-adding the controller keeps the same device network
      -- id, so SmartThings restores the device record and `added` does not
      -- fire again. Without this the tile keeps whatever it last showed, for
      -- instance "Connection lost. Trying to reconnect...", even though
      -- nothing is running. Reset the same fields device_added would have.
      controller_emit(connectionStatus.UDP("Unconnected"))
      controller_emit(hubIPSet.hubip("0.0.0.0"))
      controller_emit(hubPortSet.hubport("00000"))
    end
    -- Restore the X-talk selectors to match the controller type
    apply_xtalk_availability()
  end
  initiateSensors(driver, device)
end

function initiateSensors(driver, device)
  -- After hub reboots, check if Sensor device have been added
  local xtalkport
  if string.find(device.device_network_id, controllerLabel .. "%[(.-)%]", 0, false) then
    log.info("device.device_network_id is " ..device.device_network_id)
    local i, j = string.find(device.device_network_id, controllerLabel .."%[(.-)%]", 0, false)
    xtalkport = string.sub(device.device_network_id, i+2, j-1)
    deviceForPort[xtalkport] = device
    log.info("deviceForPort " ..xtalkport.. " is " ..tostring(deviceForPort[xtalkport]))
    log.info("[" .. device.id .. "] Initializing Nexmosphere device")
    local controllerStatus = controller_latest_state(connectionStatus.ID, "UDP", "no value")


  if string.find(tostring(device), "Presence") then
    local settingsValue
    settingsValue = deviceForPort[xtalkport]:get_latest_state("main", genericSensorNexmosphereOutputMode.ID, "mode", "no value", "no value")
    if settingsValue == "Distance zones" then
      storedSettingPresenceMode[xtalkport] = "1"
    elseif settingsValue == "Absolute distance" then
      storedSettingPresenceMode[xtalkport] = "2"
    end
   
    settingsValue = deviceForPort[xtalkport]:get_latest_state("main", presenceSensorNexmosphereChangeForTrigger.ID, "change", "no value", "no value")
    storedSettingPresenceChangeForTrigger[xtalkport] = settingsValue

    settingsValue = deviceForPort[xtalkport]:get_latest_state("main", presenceSensorNexmosphereRangeOfInterest.ID, "range", "no value", "no value")
    local i, j = string.find(settingsValue, "0")
    local settingsValueForSensor= string.sub(settingsValue, 0, i-1)
    storedSettingPresenceRangeOfInterest[xtalkport] = settingsValueForSensor


    if udp_client ~= nil then
      udp_client:sendto("X" .. xtalkport .. "S[4:" .. storedSettingPresenceMode[xtalkport] .."]", controllerIP, controllerPort)
      log.info("X" .. xtalkport .. "S[4:" .. storedSettingPresenceMode[xtalkport] .."] setting send to UDP controller")
      socket.sleep(0.5)
      udp_client:sendto("X" .. xtalkport .. "S[5:" .. storedSettingPresenceChangeForTrigger[xtalkport] .."]", controllerIP, controllerPort)
      log.info("X" .. xtalkport .. "S[5:" .. storedSettingPresenceChangeForTrigger[xtalkport] .."] setting send to UDP controller")
      socket.sleep(0.5)
      udp_client:sendto("X" .. xtalkport .. "S[6:" .. storedSettingPresenceRangeOfInterest[xtalkport] .."]", controllerIP, controllerPort)
      log.info("X" .. xtalkport .. "S[6:" .. storedSettingPresenceRangeOfInterest[xtalkport] .."] setting send to UDP controller")
      socket.sleep(0.5)
      if settingsValue == "Distance zones" then
        udp_client:sendto("X" .. xtalkport .. "B[ZONE?]", controllerIP, controllerPort)
        log.info("X" .. xtalkport .. "B[ZONE?] request send to UDP controller")
        socket.sleep(0.5)
      elseif settingsValue == "Absolute distance" then
        udp_client:sendto("X" .. xtalkport .. "B[DIST?]", controllerIP, controllerPort)
        log.info("X" .. xtalkport .. "B[DIST?] request send to UDP controller")
        socket.sleep(0.5)
      end
    end

  elseif string.find(tostring(device), "RFID") then

  elseif string.find(tostring(device), "Ambient") then
    local settingsValue
    settingsValue = deviceForPort[xtalkport]:get_latest_state("main", genericSensorNexmosphereOutputMode.ID, "mode", "no value", "no value")
    if settingsValue == "Lux range" then
      storedSettingAmbientMode[xtalkport] = "1"
    elseif settingsValue == "Lux value" then
      storedSettingAmbientMode[xtalkport] = "2"
    end
   
    settingsValue = deviceForPort[xtalkport]:get_latest_state("main", ambientLightSensorNexmosphereChangeForTrigger.ID, "change", "no value", "no value")
    storedSettingAmbientChangeForTrigger[xtalkport] = settingsValue

    if udp_client ~= nil then
      udp_client:sendto("X" .. xtalkport .. "S[4:" .. storedSettingAmbientMode[xtalkport] .."]", controllerIP, controllerPort)
      log.info("X" .. xtalkport .. "S[4:" .. storedSettingAmbientMode[xtalkport] .."] setting send to UDP controller")
      socket.sleep(0.5)
      udp_client:sendto("X" .. xtalkport .. "S[5:" .. storedSettingAmbientChangeForTrigger[xtalkport] .."]", controllerIP, controllerPort)
      log.info("X" .. xtalkport .. "S[5:" .. storedSettingAmbientChangeForTrigger[xtalkport] .."] setting send to UDP controller")
      socket.sleep(0.5)
      if settingsValue == "Lux value" then
        udp_client:sendto("X" .. xtalkport .. "B[LUX?]", controllerIP, controllerPort)
        log.info("X" .. xtalkport .. "B[LUX?] request send to UDP controller")
        socket.sleep(0.5)
      end
    end

  elseif string.find(tostring(device), "Temperature") then
    if udp_client ~= nil then
      udp_client:sendto("X" .. xtalkport .. "S[4:3]", controllerIP, controllerPort)
      log.info("X" .. xtalkport .. "S[4:3] setting send to UDP controller")
      socket.sleep(0.5)
      udp_client:sendto("X" .. xtalkport .. "S[5:3]", controllerIP, controllerPort)
      log.info("X" .. xtalkport .. "S[5:3] setting send to UDP controller")
      socket.sleep(0.5)
      udp_client:sendto("X" .. xtalkport .. "B[TEMP?]", controllerIP, controllerPort)
      log.info("X" .. xtalkport .. "B[TEMP?] setting send to UDP controller")
      socket.sleep(0.5)
      udp_client:sendto("X" .. xtalkport .. "B[HUMI?]", controllerIP, controllerPort)
      log.info("X" .. xtalkport .. "B[HUMI?] setting send to UDP controller")
      socket.sleep(0.5)
    end

  elseif string.find(tostring(device), "NFC") then
    local settingsValue
    settingsValue = deviceForPort[xtalkport]:get_latest_state("main", genericSensorNexmosphereOutputMode.ID, "mode", "no value", "no value")
    
    if settingsValue == "UID" then
      storedSettingNFCMode[xtalkport] = "1"
    elseif settingsValue == "Number" then
      storedSettingNFCMode[xtalkport] = "2"
    elseif settingsValue == "Label 1" then
      storedSettingNFCMode[xtalkport] = "3"
    elseif settingsValue == "Label 2" then
      storedSettingNFCMode[xtalkport] = "4"
    elseif settingsValue == "Label 3" then
      storedSettingNFCMode[xtalkport] = "5"
    elseif settingsValue == "UID, Number and Label 1" then
      storedSettingNFCMode[xtalkport] = "6"
    elseif settingsValue == "Label 1, 2 and 3" then
      storedSettingNFCMode[xtalkport] = "7"
    end
    
    if udp_client ~= nil then
      udp_client:sendto("X" .. xtalkport .. "S[10:" .. storedSettingNFCMode[xtalkport] .."]", controllerIP, controllerPort)
      log.info("X" .. xtalkport .. "S[10:" .. storedSettingNFCMode[xtalkport] .."] setting send to UDP controller")
      socket.sleep(0.5)
      udp_client:sendto("X" .. xtalkport .. "S[19:2]", controllerIP, controllerPort)
      log.info("X" .. xtalkport .. "S[19:2] setting send to UDP controller")
      socket.sleep(0.5)
    end

  elseif string.find(tostring(device), "Lidar") then
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereOutputMode.mode("Single Detection")) -- Default output mode for Lidar sensor
    stable_delay()
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereNumberAndStatus.status("exit")) -- Default Zone status
    stable_delay()
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereNumberAndStatus.number(0)) -- Default Zone number
    stable_delay()
    if udp_client ~= nil then
      udp_client:sendto("X" .. xtalkport .. "S[4:1]", controllerIP, controllerPort)
      log.info("X" .. xtalkport .. "S[4:1] setting send to UDP controller")
      socket.sleep(0.5)
    end

  -- NEO output branches removed: they were unreachable here (this whole chain
  -- is nested inside the "A[001]" X-talk DNI check above, which a NEO output
  -- DNI never matches). NEO outputs are handled by initiateNeoOutput, called
  -- from device_added and device_init.
  end

  if controllerStatus == "Connected" then
      device:online()
    else
      device:offline()
    end
  end

end

function startUDPCommunication()
  if networkSettingsGenerated == false then -- only generate newSettings when a hub reboots
    log.info("*** Create UDP socket ***")
    udp_client = socket.udp()
    udp_client:settimeout("1")
    udp_client:setsockname('*', 0)
    udp_client:setoption('broadcast', true)
    log.info(udp_client)
    log.info(udp_client:getsockname())
    hubIp, hubPort = udp_client:getsockname()
    networkSettingsGenerated = true
  end

  log.info("IP of Hub is " .. hubIp)
  log.info("Port of Hub is " .. tostring(hubPort))
  log.info("IP of Controller is set to " .. controllerIP)
  log.info("Port of Contoller is set to " .. controllerPort)
  log.info("Intializing UDP communication settings of Nexmosphere controller")
  controller_emit(hubIPSet.hubip(tostring(hubIp)))
  stable_delay()
  controller_emit(hubPortSet.hubport(tostring(hubPort)))
  stable_delay()

  -- Set Nexmosphere controller Destination IP and port.
  -- These sends are logged because a failure here is otherwise invisible:
  -- sendto returns nil plus an error rather than raising, so a send that never
  -- leaves the hub looks exactly like a controller that simply never replies.
  local function send_setting(command)
    local sent, send_err = udp_client:sendto(command, controllerIP, controllerPort)
    if sent == nil then
      log.error(command .. " could NOT be sent to " .. tostring(controllerIP)
                .. ":" .. tostring(controllerPort) .. " -- " .. tostring(send_err))
    else
      log.info(command .. " send to " .. tostring(controllerIP)
               .. ":" .. tostring(controllerPort))
    end
    socket.sleep(0.5)
  end

  send_setting("N000B[PORTOUT=".. hubPort .."]")
  send_setting("N000B[DESTIP=".. hubIp .."]")
  send_setting("N000B[SAVE!]")

  callOnSchedule = nexmoDriver:call_on_schedule(1, handle_udp_read_loop)
  stable_delay()

  -- Detect whether this controller is a NEO620 / NEO640 so the power outputs
  -- do not have to be selected by hand. Asked again shortly after, since UDP
  -- can lose either the request or the reply.
  request_neo_model()
  nexmoDriver:call_with_delay(8, function()
    if deviceController ~= nil and deviceController:get_field("detected_neo_model") == nil then
      log.info("no model reply yet, asking the controller again")
      request_neo_model()
    end
  end, "neo_model_retry")

  if UDPDebugMode == false then
    controller_emit(connectionStatus.UDP("Connecting..."))
    stable_delay()
    for i = 1, 8 do
      local portNumber = tostring("00" ..i)
      if deviceForPort[portNumber] ~= nil then 
        deviceForPort[portNumber]:offline()
        stable_delay()
      end
    end
    neo_outputs_offline()
  else
    -- To simulate the sensor value when no sensor is connected.
    -- Always connected.
    checkIfControllerAlive = true
    noResponseCounter = 0
    settingsSend = true
    noComCounter = 0
    controller_emit(connectionStatus.UDP("Connected"))
    stable_delay()
    for i = 1, 8 do
      local portNumber = tostring("00" ..i)
      if deviceForPort[portNumber] ~= nil then 
        deviceForPort[portNumber]:online()
        stable_delay()
      end
    end
    -- was: deviceNeoOutput1:online() four times over, for outputs 1-4
    neo_outputs_online(false)
  end
end

-- Called when changing settings in SmartThings mobile app
local function prefs_update(driver, device, event, args)
  if args.old_st_store.preferences.controllerIP ~= device.preferences.controllerIP then
    controllerIP = device.preferences.controllerIP
  end

  if args.old_st_store.preferences.controllerPort ~= device.preferences.controllerPort then
    controllerPort = tonumber(device.preferences.controllerPort)
  end

  if args.old_st_store.preferences.setupCom ~= device.preferences.setupCom then
    log.info(tostring(device.preferences.setupCom))
  end

  if (device.preferences.setupCom == "START") then
      startUDPCommunication()
  elseif (device.preferences.setupCom == "STOP" and  udp_client ~= nil) then
      log.info("close udp communication")
      --udp_client:close()
      -- callOnSchedule is nil when the read loop is not running, for instance
      -- after the controller was deleted and a fresh one has just been added
      -- with the default setupCom of STOP. cancel_timer(nil) throws inside
      -- st/thread.lua, which took down the controller device thread.
      if callOnSchedule ~= nil then
        nexmoDriver:cancel_timer(callOnSchedule)
        callOnSchedule = nil
      end
      controller_emit(connectionStatus.UDP("Unconnected"))
      stable_delay()
      settingsSend = false
      for i = 1, 8 do
        local portNumber = tostring("00" ..i)
        if deviceForPort[portNumber] ~= nil then 
          deviceForPort[portNumber]:offline()
          stable_delay()
        end
      end
      neo_outputs_offline()
    end

  if args.old_st_store.preferences.setDebug ~= device.preferences.setDebug then
    if (device.preferences.setDebug == "START") then
      UDPDebugMode = true
      print("Debug Mode ON")
    elseif (device.preferences.setDebug == "STOP") then
      UDPDebugMode = false
      print("Debug Mode OFF")
    end
  end

  if string.find(tostring(device), "Lidar") then
    print(driver, device, event, args)

    local k, l = string.find(device.device_network_id, controllerLabel .."%[(.-)%]", 0, false)
    local xtalkport = string.sub(device.device_network_id, k+2, l-1)
  
    if args.old_st_store.preferences.RECALFOI ~= device.preferences.RECALFOI then
      if (device.preferences.RECALFOI == "SET") then
        print("ReCALFOI Callded")
        -- Example input string
        local input = device.preferences.DFOI
        -- Table to store extracted coordinates
        local coordinates = {}
        -- Extract coordinates using pattern matching
        for x, y in input:gmatch("%(?%s*([%-+]?%d+)%s*,%s*([%-+]?%d+)%s*%)") do
          if #coordinates < 10 then
            table.insert(coordinates, {x = tonumber(x), y = tonumber(y)})
          else
            break
          end
        end

        -- Output the formatted result
        for i, coord in ipairs(coordinates) do
          -- Format with sing and 3 digits (e.g., +010, -005)
          local x_str = string.format("%+04d", coord.x)
          local y_str = string.format("%+04d", coord.y)
          -- Format and print the output line
          local index = string.format("%02d", i)
          local foi = "X" .. xtalkport .. "B[FOICORNER" .. index .. "=" .. x_str .. "," .. y_str .. "]"
          print(foi)
          udp_client:sendto(foi, controllerIP, controllerPort)
          socket.sleep(0.5)
        end

        local recalfoi = "X" .. xtalkport .. "B[RECALCULATEFOI]"      
        print(recalfoi)
        udp_client:sendto(recalfoi, controllerIP, controllerPort)
        socket.sleep(0.5)
      end
    end

    if args.old_st_store.preferences.SETAZ ~= device.preferences.SETAZ then
      if (device.preferences.SETAZ == "SET") then
        print("setAZ Callded")

        -- Example input string
        local input = device.preferences.DAZ
        -- Table to store parsed data
        local data_list = {}

        -- Extract up to 24 sets of (x, y, a, b)
        for x, y, a, b in input:gmatch("%(?%s*([%-+]?%d+)%s*,%s*([%-+]?%d+)%s*,%s*([%-+]?%d+)%s*,%s*([%-+]?%d+)%s*%)") do
          if #data_list < 24 then
            table.insert(data_list, {
              x = tonumber(x),
              y = tonumber(y),
              a = tonumber(a),
              b = tonumber(b)
            })
          else
            break
          end
        end

        -- Format each entry
        for i, item in ipairs(data_list) do
          local x_str = string.format("%+04d", item.x)
          local y_str = string.format("%+04d", item.y)          
          local a_str = string.format("%03d", item.a)
          local b_str = string.format("%03d", item.b)          
          local index = string.format("%02d", i)
          local activezone = "X" .. xtalkport .. "B[ZONE" .. index .. "=" .. x_str .. "," .. y_str .. "," .. a_str .. "," .. b_str .. "]"
          print(activezone)
          udp_client:sendto(activezone, controllerIP, controllerPort)
          socket.sleep(0.5)
        end
      end
    end
  end
end

local function initializeNFC(xtalkport)
  deviceForPort[xtalkport]:emit_event(nfcReaderNexmosphereUID.UID("-", {state_change = true})) 
  stable_delay()
  deviceForPort[xtalkport]:emit_event(nfcReaderNexmosphereTagNumber.number(0, {state_change = true}))
  stable_delay()
  deviceForPort[xtalkport]:emit_event(nfcReaderNexmosphereLabel1.text("-", {state_change = true})) 
  stable_delay()
  deviceForPort[xtalkport]:emit_event(nfcReaderNexmosphereLabel2.text("-", {state_change = true})) 
  stable_delay()
  deviceForPort[xtalkport]:emit_event(nfcReaderNexmosphereLabel3.text("-", {state_change = true})) 
  stable_delay()
  deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("-", {state_change = true})) 
  stable_delay()
end

-- Interval loop for reading broadcasted messages
function handle_udp_read_loop()
  log.info("Start UDP read loop")

  while true do
    -- The controller has been deleted. cancel_timer cannot interrupt an
    -- invocation that is already running, so without this the loop carries on
    -- reading UDP and emitting to devices that are in the middle of being
    -- removed, competing with those deletions for driver time.
    if deviceController == nil then
      log.info("Controller is gone, stopping UDP read loop")
      break
    end

    if consecutiveMessageCounter == 10 then 
        consecutiveMessageCounter = 0
        break
    end
    local data, dataIP, dataPort = udp_client:receivefrom()
    local xtalkport
    log.info(data)

    -- To simulate the sensor value when no sensor is connected.
    -- Always connected.
    log.info("UDP Debug Mode = " .. tostring(UDPDebugMode))
    if UDPDebugMode == true then
      checkIfControllerAlive = true
      noResponseCounter = 0
      noComCounter = 0
    end

-- check X-talk address of data, so that events can be send to the correct device
    if data ~= nil and string.find(data, "X(.-)%[", 0, false) then
      local i, j = string.find(data, "X(.-)%[", 0, false)
      xtalkport = string.sub(data, i+1, j-2)
      if i+1 == j-1 then -- in case no X-talk address X00x but instead XR (RFID sensor)
        xtalkport = "XR" 
      end
      log.info("Incoming data from xtalk port " ..xtalkport.. " belonging to device " ..tostring(deviceForPort[xtalkport]))
      consecutiveMessageCounter = consecutiveMessageCounter + 1
      noComCounter = 0
    end

 -- Data coming from device that has not yet been created.
    if data ~= nil and xtalkport ~= nil and xtalkport ~= "XR" and deviceForPort[xtalkport] == nil then 
      log.info("Incoming data from a sensor for which no device has been created (yet)")

 -- Presence sensor
    -- Distance in zones
    elseif data ~= nil and string.find(data, "Dz=") then
      local i, j = string.find(data, "Dz=")
      local sensorValue = string.sub(data, j+1, j+2)
      deviceForPort[xtalkport]:emit_event(presenceSensorNexmosphereDistanceZone.distanceZone(sensorValue))
      stable_delay()
      if sensorValue == "AB" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("0-10 cm, zone AB")) -- Summary for Presence sensor
      elseif sensorValue == "01" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("11-25 cm, zone 01")) -- Summary for Presence sensor
      elseif sensorValue == "02" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("25-50 cm, zone 02")) -- Summary for Presence sensor
      elseif sensorValue == "03" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("50-75 cm, zone 03")) -- Summary for Presence sensor
      elseif sensorValue == "04" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("75-100 cm, zone 04")) -- Summary for Presence sensor
      elseif sensorValue == "05" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("100-125 cm, zone 05")) -- Summary for Presence sensor
      elseif sensorValue == "06" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("125-150 cm, zone 06")) -- Summary for Presence sensor
      elseif sensorValue == "07" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("150-175 cm, zone 07")) -- Summary for Presence sensor
      elseif sensorValue == "08" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("175-200 cm, zone 08")) -- Summary for Presence sensor
      elseif sensorValue == "09" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("200-225 cm, zone 09")) -- Summary for Presence sensor
      elseif sensorValue == "10" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("225-250 cm, zone 10")) -- Summary for Presence sensor
      elseif sensorValue == "XX" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("Out of range, zone XX")) -- Summary for Presence sensor
      end
      stable_delay()

    -- Distance in absolute values
    elseif data ~= nil and string.find(data, "Dv=") then
      local i, j = string.find(data, "Dv=")
      local sensorValue = string.sub(data, j+1, j+3)
      local sensorValueNumber = tonumber(sensorValue)

      if sensorValue == "XXX" then
        deviceForPort[xtalkport]:emit_event(presenceSensorNexmosphereAbsoluteDistance.absoluteDistance(251))
        stable_delay()
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("Out of range, zone XX")) -- Summary for Presence sensor
      elseif sensorValueNumber == nil then
        log.warn("could not read a distance value from: " .. tostring(data))
      else
        deviceForPort[xtalkport]:emit_event(presenceSensorNexmosphereAbsoluteDistance.absoluteDistance(sensorValueNumber))
        stable_delay()

        if sensorValueNumber >= 0 and sensorValueNumber <= 10 then
          deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(display_number(sensorValue) .." cm, zone AB")) 
        elseif sensorValueNumber >= 11 and sensorValueNumber <= 25 then
          deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(display_number(sensorValue) .." cm, zone 01")) 
        elseif sensorValueNumber >= 26 and sensorValueNumber <= 50 then
          deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(display_number(sensorValue) .." cm, zone 02"))
        elseif sensorValueNumber >= 51 and sensorValueNumber <= 75 then
          deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(display_number(sensorValue) .." cm, zone 03")) 
        elseif sensorValueNumber >= 76 and sensorValueNumber <= 100 then
          deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(display_number(sensorValue) .." cm, zone 04"))
        elseif sensorValueNumber >= 101 and sensorValueNumber <= 125 then
          deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(display_number(sensorValue) .." cm, zone 05")) 
        elseif sensorValueNumber >= 126 and sensorValueNumber <= 150 then
          deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(display_number(sensorValue) .." cm, zone 06")) 
        elseif sensorValueNumber >= 151 and sensorValueNumber <= 175 then
          deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(display_number(sensorValue) .." cm, zone 07")) 
        elseif sensorValueNumber >= 176 and sensorValueNumber <= 200 then
          deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(display_number(sensorValue) .." cm, zone 08")) 
        elseif sensorValueNumber >= 201 and sensorValueNumber <= 225 then
          deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(display_number(sensorValue) .." cm, zone 09")) 
        elseif sensorValueNumber >= 226 and sensorValueNumber <= 250 then
          deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(display_number(sensorValue) .." cm, zone 10")) 
        end
        stable_delay()
      end

 -- RFID sensor

    -- Tag Lifted
    elseif data ~= nil and string.find(data, "XR[PU", 1, true) then
      local i, j = string.find(data, "XR[PU", 1, true)
      local sensorValue = string.sub(data, j+1, j+3)
      local sensorNumber = tonumber(sensorValue)
      if sensorNumber == nil then
        log.warn("could not read an RFID tag number from: " .. tostring(data))
      else

      -- In case of multiple RFID sensors, these sensors will act as 1 sensor.
      -- This means all RFID sensors get updated in case a tag is lifted or placed.
      -- IMPROVE: try to implement mechanism that RFID sensors can work as separate units
      for i = 1, 8 do
        local xtalkportRFID = tostring("00" ..i)
        if string.find(tostring(deviceForPort[xtalkportRFID]), "RFID") then
          deviceForPort[xtalkportRFID]:emit_event(genericSensorNexmosphereNumberAndStatus.number(sensorNumber))
          stable_delay()
          deviceForPort[xtalkportRFID]:emit_event(genericSensorNexmosphereNumberAndStatus.status("lifted"))
          stable_delay()
        end
      end
      end

    -- Tag Placed
    elseif data ~= nil and string.find(data, "XR[PB", 1, true) then
      local i, j = string.find(data, "XR[PB", 1, true)
      local sensorValue = string.sub(data, j+1, j+3)
      local sensorNumber = tonumber(sensorValue)
      if sensorNumber == nil then
        log.warn("could not read an RFID tag number from: " .. tostring(data))
      else

      -- In case of multiple RFID sensors, these sensors will act as 1 sensor.
      -- This means all RFID sensors get updated in case a tag is lifted or placed.
      -- IMPROVE: try to implement mechanism that RFID sensors can work as separate units
        
      for i = 1, 8 do
        local xtalkportRFID = tostring("00" ..i)
        if string.find(tostring(deviceForPort[xtalkportRFID]), "RFID") then
          deviceForPort[xtalkportRFID]:emit_event(genericSensorNexmosphereNumberAndStatus.number(sensorNumber))
          stable_delay()
          deviceForPort[xtalkportRFID]:emit_event(genericSensorNexmosphereNumberAndStatus.status("placed"))
          stable_delay()
        end
      end
      end
  -- Ambient light sensor

    -- Lux Value
    elseif data ~= nil and string.find(data, "Av=") then
      local i, j = string.find(data, "Av=")
      local sensorValue = string.sub(data, j+1, j+6)
      local sensorValueNumber = tonumber(sensorValue)
      if sensorValueNumber ~= nil then
        deviceForPort[xtalkport]:emit_event(ambientLightSensorNexmosphereLuxValue.luxValue(sensorValueNumber))
      else
        -- A malformed reading would otherwise make the range comparisons below
        -- compare nil with a number, which throws inside the read loop
        log.warn("could not read a lux value from: " .. tostring(data))
        sensorValueNumber = -1
      end
      stable_delay()
      if sensorValueNumber >= 0 and sensorValueNumber <= 1 then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(display_number(sensorValue) .." lux, range 1"))
      elseif sensorValueNumber >= 2 and sensorValueNumber <= 50 then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(display_number(sensorValue) .." lux, range 2"))
      elseif sensorValueNumber >= 51 and sensorValueNumber <= 250 then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(display_number(sensorValue) .." lux, range 3"))
      elseif sensorValueNumber >= 251 and sensorValueNumber <= 1000 then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(display_number(sensorValue) .." lux, range 4")) 
      elseif sensorValueNumber >= 1000 and sensorValueNumber <= 5000 then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(display_number(sensorValue) .." lux, range 5")) 
      elseif sensorValueNumber >= 5000 and sensorValueNumber <= 15000 then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(display_number(sensorValue) .." lux, range 6")) 
      elseif sensorValueNumber >= 15000 and sensorValueNumber <= 40000 then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(display_number(sensorValue) .." lux, range 7")) 
      elseif sensorValueNumber >= 40000 and sensorValueNumber <= 80000 then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(display_number(sensorValue) .." lux, range 8")) 
      elseif sensorValueNumber >= 80000 and sensorValueNumber <= 120000 then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(display_number(sensorValue) .." lux, range 9")) 
      end
      stable_delay()

    -- Lux Range
    elseif data ~= nil and string.find(data, "Ar=") then
      local i, j = string.find(data, "Ar=")
      local sensorValue = string.sub(data, j+1, j+1)
      deviceForPort[xtalkport]:emit_event(ambientLightSensorNexmosphereLuxRange.luxRange(tonumber(sensorValue)))
      stable_delay()
      if sensorValue == "1" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("0-1 lux, range 1"))
      elseif sensorValue == "2" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("1-50 lux, range 2"))
      elseif sensorValue == "3" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("50-250 lux, range 3"))
      elseif sensorValue == "4" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("250-1K lux, range 4")) 
      elseif sensorValue == "5" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("1K-5K lux, range 5")) 
      elseif sensorValue == "6" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("5K-15K lux, range 6")) 
      elseif sensorValue == "7" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("15K-40K lux, range 7")) 
      elseif sensorValue == "8" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("50K-80K lux, range 8")) 
      elseif sensorValue == "9" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text("80K-120K lux, range 9")) 
      end
      stable_delay()
  -- Temperature and Humidity sensor

    -- Temperature measurement
    elseif data ~= nil and string.find(data, "Tv=") then
      local i, j = string.find(data, "Tv=")
      local rawSensorValue = string.sub(data, j+1, j+5)
      local sensorValue = rawSensorValue:gsub( ",", ".")
      deviceForPort[xtalkport]:emit_event(tempHumiSensorNexmosphereTemperatureMeasurement.temperature({value = tonumber(sensorValue), unit = "C"}))
      stable_delay()
 
    -- Humidity Measurement
    elseif data ~= nil and string.find(data, "Hv=") then
      local i, j = string.find(data, "Hv=")
      local sensorValue = string.sub(data, j+1, j+2)
      deviceForPort[xtalkport]:emit_event(tempHumiSensorNexmosphereHumidityMeasurement.humidity({value = tonumber(sensorValue), unit = "%"}))
      stable_delay()
          

  -- NFC Reader

    -- UID
    elseif data ~= nil and string.find(data, "TD=UID:") then
      local i, j = string.find(data, "TD=UID:")
      local sensorValue = string.sub(data, j+1, j+14)
      print(data)
      deviceForPort[xtalkport]:emit_event(nfcReaderNexmosphereUID.UID(sensorValue))
      stable_delay()
      nfcUID = sensorValue

    -- Tag number
    elseif data ~= nil and string.find(data, "TD=TNR:") then
      local i, j = string.find(data, "TD=TNR:")
      local sensorValue = string.sub(data, j+1, j+5)
      deviceForPort[xtalkport]:emit_event(nfcReaderNexmosphereTagNumber.number(tonumber(sensorValue)))
      stable_delay()
      nfcNumber = sensorValue


    -- Text label 1
    elseif data ~= nil and string.find(data, "TD=LB1:") then
      local i, j = string.find(data, "TD=LB1:")
      local k, l = string.find(data, "]")
      local sensorValue = string.sub(data, j+1, k-1)
      if j+1 == k then
        sensorValue = "<empty>"
      end
      deviceForPort[xtalkport]:emit_event(nfcReaderNexmosphereLabel1.text(sensorValue))
      stable_delay()
      nfcLabel1 = sensorValue


    -- Text label 2
    elseif data ~= nil and string.find(data, "TD=LB2:") then
      local i, j = string.find(data, "TD=LB2:")
      local k, l = string.find(data, "]")
      local sensorValue = string.sub(data, j+1, k-1)
      if j+1 == k then
        sensorValue = "<empty>"
      end
      deviceForPort[xtalkport]:emit_event(nfcReaderNexmosphereLabel2.text(sensorValue))
      stable_delay()
      nfcLabel2 = sensorValue


    -- Text label 3
    elseif data ~= nil and string.find(data, "TD=LB3:") then
      local i, j = string.find(data, "TD=LB3:")
      local k, l = string.find(data, "]")
      local sensorValue = string.sub(data, j+1, k-1)
      if j+1 == k then
        sensorValue = "<empty>"
      end
      deviceForPort[xtalkport]:emit_event(nfcReaderNexmosphereLabel3.text(sensorValue))
      stable_delay()
      nfcLabel3 = sensorValue

    -- update Summary on tag removal
    elseif data ~= nil and string.find(data, "TR=") then
      initializeNFC(xtalkport)



 -- Lidar sensor
      -- Zone enter
    elseif data ~= nil and string.find(data, "ENTER") then
      local i, j = string.find(data, "ZONE")
      local sensorValue = string.sub(data, j+1, j+2)
      deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereNumberAndStatus.number(tonumber(sensorValue)))
      stable_delay()
      deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereNumberAndStatus.status("enter"))
      stable_delay()

    -- Zone exit
    elseif data ~= nil and string.find(data, "EXIT") then
      local i, j = string.find(data, "ZONE")
      local sensorValue = string.sub(data, j+1, j+2)
      deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereNumberAndStatus.number(tonumber(sensorValue)))
      stable_delay()
      deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereNumberAndStatus.status("exit"))
      stable_delay()


 --NEO power measurements
      -- All four outputs are handled by handle_neo_output_message, which
      -- derives the output number from the message and nil guards the device
      -- lookup. Previously each output had its own ~35 line branch calling
      -- emit_event on a possibly nil global, which could throw inside this
      -- read loop and take the whole loop down.
    elseif data ~= nil and string.find(data, "OUTPUT") and handle_neo_output_message(data) then
      stable_delay()

      -- Model auto-detection: decides whether this controller is a NEO620,
      -- a NEO640, or has no switchable power outputs at all
    elseif data ~= nil and handle_neo_model_reply(data) then
      stable_delay()


  -- Check if controller alive at startup
    elseif data == nil and settingsSend == false then
      udp_client:sendto("N000B[IDENTIFY=ALL]", controllerIP, controllerPort)
      log.info("Identifying Nexmosphere UDP controllers...")
      break

  -- Check if controller is still alive during opertation
    elseif data == nil and checkIfControllerAlive == true then
      udp_client:sendto("N000B[MAC?]", controllerIP, controllerPort)
      log.info("Checking if controller is still alive...")
      noResponseCounter = noResponseCounter + 1

      if noResponseCounter > 2 then
        settingsSend = false
        checkIfControllerAlive = false
        noResponseCounter = 0
        controller_emit(connectionStatus.UDP("Connection lost. Trying to reconnect..."))
        stable_delay()
        for i = 1, 8 do
          local portNumber = tostring("00" ..i)
          if deviceForPort[portNumber] ~= nil then 
            deviceForPort[portNumber]:offline()
            stable_delay()
          end
        end
        -- was `deviceForNeo`, an undeclared leftover from the single-device
        -- design: always nil, so the NEO outputs were never marked offline here
        neo_outputs_offline()
      end
      break

    elseif data ~= nil and string.find(data, "MAC") then
      checkIfControllerAlive = false
      noResponseCounter = 0
      noComCounter = 0
      log.info("Controller connection verified")

  -- Send sensor settings once at startup
    elseif data ~= nil and string.find(data, "N000B[IP=", 1, true) then
      log.info("*** UDP Controller Identified ***")
      log.info("Sending sensor settings in case:")
      log.info("- sensors were added before UDP connection was alive")
      log.info("- the Nexmosphere controller repowered")

      controller_emit(connectionStatus.UDP("Initiating settings"))
      stable_delay()

      -- Find out whether this controller is a NEO with power outputs. The
      -- reply is handled by handle_neo_model_reply; no reply means no outputs.
      request_neo_model()
      socket.sleep(0.5)

      for i = 1, 8 do

        local xtalkportSet = tostring("00" ..i)

        if string.find(tostring(deviceForPort[xtalkportSet]), "Presence") then
          deviceForPort[xtalkportSet]:online()
          udp_client:sendto("X" .. xtalkportSet .. "S[4:"..storedSettingPresenceMode[xtalkportSet].."]", controllerIP, controllerPort)
          log.info("X" .. xtalkportSet .. "S[4:"..storedSettingPresenceMode[xtalkportSet].."] setting send to UDP controller")
          socket.sleep(0.5)
          udp_client:sendto("X" .. xtalkportSet .. "S[5:"..storedSettingPresenceChangeForTrigger[xtalkportSet].."]", controllerIP, controllerPort)
          log.info("X" .. xtalkportSet .. "S[5:"..storedSettingPresenceChangeForTrigger[xtalkportSet].."] setting send to UDP controller")
          socket.sleep(0.5)
          udp_client:sendto("X" .. xtalkportSet .. "S[6:"..storedSettingPresenceRangeOfInterest[xtalkportSet].."]", controllerIP, controllerPort)
          log.info("X" .. xtalkportSet .. "S[6:"..storedSettingPresenceRangeOfInterest[xtalkportSet].."] setting send to UDP controller")
          socket.sleep(0.5)
          if storedSettingPresenceMode[xtalkportSet] == "1" then
            udp_client:sendto("X" .. xtalkportSet .. "B[ZONE?]", controllerIP, controllerPort)
            log.info("X" .. xtalkportSet .. "B[ZONE?] request send to UDP controller")
            socket.sleep(0.5)
           elseif storedSettingPresenceMode[xtalkportSet] == "2" then
            udp_client:sendto("X" .. xtalkportSet .. "B[DIST?]", controllerIP, controllerPort)
            log.info("X" .. xtalkportSet .. "B[DIST?] request send to UDP controller")
            socket.sleep(0.5)

          end
        elseif string.find(tostring(deviceForPort[xtalkportSet]), "Ambient") then
          deviceForPort[xtalkportSet]:online()
          udp_client:sendto("X" .. xtalkportSet .. "S[4:"..storedSettingAmbientMode[xtalkportSet].."]", controllerIP, controllerPort)
          log.info("X" .. xtalkportSet .. "S[4:"..storedSettingAmbientMode[xtalkportSet].."] setting send to UDP controller")
          socket.sleep(0.5)
          udp_client:sendto("X" .. xtalkportSet .. "S[5:"..storedSettingAmbientChangeForTrigger[xtalkportSet].."]", controllerIP, controllerPort)
          log.info("X" .. xtalkportSet .. "S[5:"..storedSettingAmbientChangeForTrigger[xtalkportSet].."] setting send to UDP controller")
          socket.sleep(0.5)
          if storedSettingAmbientMode[xtalkportSet] == "2" then
            udp_client:sendto("X" .. xtalkportSet .. "B[LUX?]", controllerIP, controllerPort)
            log.info("X" .. xtalkportSet .. "B[LUX?] request send to UDP controller")
            socket.sleep(0.5)
          end
        elseif string.find(tostring(deviceForPort[xtalkportSet]), "Temperature") then
          deviceForPort[xtalkportSet]:online()
          udp_client:sendto("X" .. xtalkportSet .. "S[4:3]", controllerIP, controllerPort)
          log.info("X" .. xtalkportSet .. "S[4:3] setting send to UDP controller")
          socket.sleep(0.5)
          udp_client:sendto("X" .. xtalkportSet .. "S[5:3]", controllerIP, controllerPort)
          log.info("X" .. xtalkportSet .. "S[5:3] setting send to UDP controller")
          socket.sleep(0.5)
          udp_client:sendto("X" .. xtalkportSet .. "B[TEMP?]", controllerIP, controllerPort)
          log.info("X" .. xtalkportSet .. "B[TEMP?] request send to UDP controller")
          socket.sleep(0.5)
          udp_client:sendto("X" .. xtalkportSet .. "B[HUMI?]", controllerIP, controllerPort)
          log.info("X" .. xtalkportSet .. "B[HUMI?] request send to UDP controller")
          socket.sleep(0.5)
        elseif string.find(tostring(deviceForPort[xtalkportSet]), "NFC") then
          deviceForPort[xtalkportSet]:online()
          udp_client:sendto("X" .. xtalkportSet .. "S[10:" .. storedSettingNFCMode[xtalkportSet] .."]", controllerIP, controllerPort)
          log.info("X" .. xtalkportSet .. "S[10:" .. storedSettingNFCMode[xtalkportSet] .."] setting send to UDP controller")
          socket.sleep(0.5)
          udp_client:sendto("X" .. xtalkportSet .. "S[19:2]", controllerIP, controllerPort)
          log.info("X" .. xtalkportSet .. "S[19:2] setting send to UDP controller")
          socket.sleep(0.5)
        elseif string.find(tostring(deviceForPort[xtalkportSet]), "Lidar") then
          deviceForPort[xtalkportSet]:online()
          udp_client:sendto("X" .. xtalkportSet .. "S[4:1]", controllerIP, controllerPort)
          log.info("X" .. xtalkportSet .. "S[4:1] setting send to UDP controller")
          socket.sleep(0.5)
        elseif string.find(tostring(deviceForPort[xtalkportSet]), "RFID") then
          deviceForPort[xtalkportSet]:online()
        end
      end
      
      -- Bring every bound NEO output online, query its state and re-arm the
      -- autosend reporting. The output-4 branch previously queried
      -- OUTPUT1STATUS?, so output 4 never refreshed after a reconnect.
      neo_outputs_online(true)

      settingsSend = true
      noComCounter = 0
      controller_emit(connectionStatus.UDP("Connected"))
      stable_delay()


    else
      consecutiveMessageCounter = 0

      if settingsSend == true and noComCounter >= 5 and checkIfControllerAlive == false then
        checkIfControllerAlive = true
      else
        noComCounter = noComCounter + 1
      end
      break
    end

  --NFC Summary
    if data ~= nil and xtalkport ~= nil and string.find(data, "TD=") then
      local settingsValue = deviceForPort[xtalkport]:get_latest_state("main", genericSensorNexmosphereOutputMode.ID, "mode", "no value", "no value")
      if settingsValue == "UID" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(nfcUID)) 
      elseif settingsValue == "Number" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(nfcNumber)) 
      elseif settingsValue == "Label 1" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(nfcLabel1)) 
      elseif settingsValue == "Label 2" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(nfcLabel2)) 
      elseif settingsValue == "Label 3" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(nfcLabel3)) 
      elseif settingsValue == "UID, Number and Label 1" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(nfcUID.." / "..nfcNumber.." / "..nfcLabel1)) 
      elseif settingsValue == "Label 1, 2 and 3" then
        deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereSummary.text(nfcLabel1.." / "..nfcLabel2.." / "..nfcLabel3)) 
      end
      stable_delay()
    end
  end
end




function handler_neo(driver, device, command)
  log.info("handler_neo")
  log.debug(command)

  local newdevice = command.args.device
  device:emit_event(capabilities[command.capability].device(newdevice, {state_change = true}))
  stable_delay()


  local desired_count = neoOutputCountForModel[newdevice]
  if desired_count == nil then
    log.warn("unknown NEO model selected: " .. tostring(newdevice))
    return
  end

  sync_neo_outputs(driver, desired_count)
  apply_xtalk_availability()
end

-- The device that received the command is the SECOND argument. The previous
-- code compared `command.device` (which is not a field on the command table,
-- so always nil) against deviceNeoOutput1.id in all four branches, so no
-- branch ever matched and the toggle silently did nothing.
function handler_switch_on(driver, device, command)
  neo_switch_set(device, "ON")
end

function handler_switch_off(driver, device, command)
  neo_switch_set(device, "OFF")
end

local cap2xtalk = {
  [xtalk["001"].ID] = "001",
  [xtalk["002"].ID] = "002",
  [xtalk["003"].ID] = "003",
  [xtalk["004"].ID] = "004",
  [xtalk["005"].ID] = "005",
  [xtalk["006"].ID] = "006",
  [xtalk["007"].ID] = "007",
  [xtalk["008"].ID] = "008",

}

function handler_xtalk(driver, device, command)
  log.info("handler_xtalk")
  log.debug(command)

  local newdevice = command.args.device
  device:emit_event(capabilities[command.capability].device(newdevice, {state_change = true}))
  stable_delay()

  local xtalk
  xtalk = cap2xtalk[command.capability]

  -- Safety net: a NEO controller has no X-talk interfaces above 004, so refuse
  -- to create anything there even if a stale selector still offers it.
  if controller_is_neo() and tonumber(xtalk) > NEO_XTALK_PORTS then
    log.warn("X-talk port " .. tostring(xtalk) .. " does not exist on a NEO controller, ignoring")
    -- The local `xtalk` above shadows the capability table of the same name,
    -- so the capability is reached through command.capability, as the emit at
    -- the top of this handler does.
    device:emit_event(capabilities[command.capability].device("None", {state_change = true}))
    stable_delay()
    apply_xtalk_availability()
    return
  end

  if newdevice == "Presence" then
    local metadata_Presence = {
      type = "LAN",
      device_network_id = controllerLabel .."[" .. xtalk .. "] NEX_XY241",
      label = controllerLabel .."[" .. xtalk .. "]" .. " Presence sensor",
      profile = "XY200SERIES.v5",
      manufacturer = "Nexmosphere",
      model = "v1",
      vendor_provided_label = nil
    }
    driver:try_create_device(metadata_Presence)

  elseif newdevice == "RFID" then
    local metadata_rfid = {
      type = "LAN",
      device_network_id = controllerLabel .."[" .. xtalk .. "] NEX_XRDR1",
      label = controllerLabel .."[" .. xtalk .. "]" .. " RFID sensor",
      profile = "XRDR1.v4",
      manufacturer = "Nexmosphere",
      model = "v1",
      vendor_provided_label = nil
    }
    driver:try_create_device(metadata_rfid)


  elseif newdevice == "Ambient light" then
    local metadata_ambientlight = {
      type = "LAN",
      device_network_id = controllerLabel .."[" .. xtalk .. "] NEX_XEA20",
      label = controllerLabel .."[" .. xtalk .. "] Ambient light sensor",
      profile = "XEA20.v4",
      manufacturer = "Nexmosphere",
      model = "v1",
      vendor_provided_label = nil
  }
  driver:try_create_device(metadata_ambientlight)

  elseif newdevice == "Temperature" then
    local metadata_temphumi = {
      type = "LAN",
      device_network_id = controllerLabel .."[" .. xtalk .. "] NEX_XET50",
      label = controllerLabel .."[" .. xtalk .. "] Temperature sensor",
      profile = "XET50.v4",
      manufacturer = "Nexmosphere",
      model = "v1",
      vendor_provided_label = nil
  }
  driver:try_create_device(metadata_temphumi)

  elseif newdevice == "NFC" then
    local metadata_nfc = {
      type = "LAN",
      device_network_id = controllerLabel .. "[" .. xtalk .. "] NEX_XRDR2",
      label = controllerLabel .. "[" .. xtalk .. "] NFC Reader",
      profile = "XRDR2.v4",
      manufacturer = "Nexmosphere",
      model = "v1",
      vendor_provided_label = nil
  }
  driver:try_create_device(metadata_nfc)


  elseif newdevice == "Lidar" then
    local metadata_lidar = {
    type = "LAN",
    device_network_id = controllerLabel .."[" .. xtalk .. "]" .. "NEX_XQL2",
    label = controllerLabel .."[" .. xtalk .. "]" .. " Lidar sensor",
    profile = "XQL2.v6",
    manufacturer = "Nexmosphere",
    model = "v1",
    vendor_provided_label = nil
  }
  driver:try_create_device(metadata_lidar)


  elseif newdevice == "None" then
    if deviceForPort[xtalk] ~= nil then
      log.info("trying to delete device " ..deviceForPort[xtalk].id)
      driver:try_delete_device(deviceForPort[xtalk].id)
    end
  end
end

function set_Mode_handler(driver, device, command)
  log.debug("set_Mode_handler")

  local k, l = string.find(device.device_network_id, controllerLabel .."%[(.-)%]", 0, false)
  local xtalkport = string.sub(device.device_network_id, k+2, l-1)

--Presence sensor
  if command.args.mode == "Distance zones" then
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereOutputMode.mode("Distance zones", {state_change = true}))
    stable_delay()
    udp_client:sendto("X" .. xtalkport .. "S[4:1]", controllerIP, controllerPort)
    storedSettingPresenceMode[xtalkport] = "1"
  end

  if  command.args.mode == "Absolute distance" then
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereOutputMode.mode("Absolute distance", {state_change = true}))
    stable_delay()
    udp_client:sendto("X" .. xtalkport .. "S[4:2]", controllerIP, controllerPort)
    storedSettingPresenceMode[xtalkport] = "2"
  end

--Ambient light sensor
  if command.args.mode == "Lux value" then
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereOutputMode.mode("Lux value", {state_change = true}))
    stable_delay()
    udp_client:sendto("X" .. xtalkport .. "S[4:2]", controllerIP, controllerPort)
    storedSettingAmbientMode[xtalkport] = "2"
  end

  if  command.args.mode == "Lux range" then
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereOutputMode.mode("Lux range", {state_change = true}))
    stable_delay()
    udp_client:sendto("X" .. xtalkport .. "S[4:1]", controllerIP, controllerPort)
    storedSettingAmbientMode[xtalkport] = "1"
  end

--NFC Reader
  if  command.args.mode == "UID" then
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereOutputMode.mode("UID", {state_change = true}))
    stable_delay()
    initializeNFC(xtalkport)
    udp_client:sendto("X" .. xtalkport .. "S[10:1]", controllerIP, controllerPort)
    storedSettingNFCMode[xtalkport] = "1"
    socket.sleep(0.5)
    udp_client:sendto("X" .. xtalkport .. "B[UID?]", controllerIP, controllerPort)
  end

  if  command.args.mode == "Number" then
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereOutputMode.mode("Number", {state_change = true}))
    stable_delay()
    initializeNFC(xtalkport)
    udp_client:sendto("X" .. xtalkport .. "S[10:2]", controllerIP, controllerPort)
    storedSettingNFCMode[xtalkport] = "2"
    socket.sleep(0.5)
    udp_client:sendto("X" .. xtalkport .. "B[TNR?]", controllerIP, controllerPort)
  end

  if  command.args.mode == "Label 1" then
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereOutputMode.mode("Label 1", {state_change = true}))
    stable_delay()
    initializeNFC(xtalkport)
    udp_client:sendto("X" .. xtalkport .. "S[10:3]", controllerIP, controllerPort)
    storedSettingNFCMode[xtalkport] = "3"
    socket.sleep(0.5)
    udp_client:sendto("X" .. xtalkport .. "B[LB1?]", controllerIP, controllerPort)
  end

  if  command.args.mode == "Label 2" then
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereOutputMode.mode("Label 2", {state_change = true}))
    stable_delay()
    initializeNFC(xtalkport)
    udp_client:sendto("X" .. xtalkport .. "S[10:4]", controllerIP, controllerPort)
    storedSettingNFCMode[xtalkport] = "4"
    socket.sleep(0.5)
    udp_client:sendto("X" .. xtalkport .. "B[LB2?]", controllerIP, controllerPort)
  end

  if  command.args.mode == "Label 3" then
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereOutputMode.mode("Label 3", {state_change = true}))
    stable_delay()
    initializeNFC(xtalkport)
    initializeNFC(xtalkport)
    udp_client:sendto("X" .. xtalkport .. "S[10:5]", controllerIP, controllerPort)
    storedSettingNFCMode[xtalkport] = "5"
    socket.sleep(0.5)
    udp_client:sendto("X" .. xtalkport .. "B[LB3?]", controllerIP, controllerPort)
  end

  if  command.args.mode == "UID, Number and Label 1" then
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereOutputMode.mode("UID, Number and Label 1", {state_change = true}))
    stable_delay()
    initializeNFC(xtalkport)
    udp_client:sendto("X" .. xtalkport .. "S[10:6]", controllerIP, controllerPort)
    storedSettingNFCMode[xtalkport] = "6"
    socket.sleep(0.5)
    udp_client:sendto("X" .. xtalkport .. "B[UID?]", controllerIP, controllerPort)
    socket.sleep(0.5)
    udp_client:sendto("X" .. xtalkport .. "B[TNR?]", controllerIP, controllerPort)
    socket.sleep(0.5)
    udp_client:sendto("X" .. xtalkport .. "B[LB1?]", controllerIP, controllerPort)
  end

  if  command.args.mode == "Label 1, 2 and 3" then
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereOutputMode.mode("Label 1, 2 and 3", {state_change = true}))
    stable_delay()
    initializeNFC(xtalkport)
    udp_client:sendto("X" .. xtalkport .. "S[10:7]", controllerIP, controllerPort)
    storedSettingNFCMode[xtalkport] = "7"
    socket.sleep(0.5)
    udp_client:sendto("X" .. xtalkport .. "B[LB1?]", controllerIP, controllerPort)
    socket.sleep(0.5)
    udp_client:sendto("X" .. xtalkport .. "B[LB2?]", controllerIP, controllerPort)
    socket.sleep(0.5)
    udp_client:sendto("X" .. xtalkport .. "B[LB3?]", controllerIP, controllerPort)
  end

  --Lidar sensor
  if  command.args.mode == "Single Detection" then
    stable_delay()
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereOutputMode.mode("Single Detection", {state_change = true}))
    udp_client:sendto("X" .. xtalkport .. "S[4:1]", controllerIP, controllerPort)
  end

  if  command.args.mode == "Multi Detection" then
    deviceForPort[xtalkport]:emit_event(genericSensorNexmosphereOutputMode.mode("Multi Detection", {state_change = true}))
    stable_delay()
    udp_client:sendto("X" .. xtalkport .. "S[4:2]", controllerIP, controllerPort)
  end

end


function set_Change_handler_presence(driver, device, command)
  log.debug("set_Change_handler_presence")

  local k, l = string.find(device.device_network_id, controllerLabel .."%[(.-)%]", 0, false)
  local xtalkport = string.sub(device.device_network_id, k+2, l-1)

  --Presence sensor
  local settingValue = command.args.change
  deviceForPort[xtalkport]:emit_event(presenceSensorNexmosphereChangeForTrigger.change({value = tonumber(settingValue), unit = "cm"}))
  stable_delay()
  udp_client:sendto("X" .. xtalkport .. "S[5:".. settingValue .."]", controllerIP, controllerPort)
  log.info("X" .. xtalkport .. "S[5:".. settingValue .."] setting send to UDP controller")
  storedSettingPresenceChangeForTrigger[xtalkport] = settingValue
end


function set_Change_handler_ambient(driver, device, command)
  log.debug("set_Change_handler_ambient")

  local k, l = string.find(device.device_network_id, controllerLabel .."%[(.-)%]", 0, false)
  local xtalkport = string.sub(device.device_network_id, k+2, l-1)

  --Ambient light sensor
  local settingValue = command.args.change
  deviceForPort[xtalkport]:emit_event(ambientLightSensorNexmosphereChangeForTrigger.change({value = tonumber(settingValue), unit = "%"}))
  stable_delay()
  udp_client:sendto("X" .. xtalkport .. "S[5:".. settingValue .."]", controllerIP, controllerPort)
  log.info("X" .. xtalkport .. "S[5:".. settingValue .."] setting send to UDP controller")
  storedSettingAmbientChangeForTrigger[xtalkport] = settingValue
end



function set_Range_handler_presence(driver, device, command)
  log.debug("set_Range_handler_presence")

  local k, l = string.find(device.device_network_id, controllerLabel .."%[(.-)%]", 0, false)
  local xtalkport = string.sub(device.device_network_id, k+2, l-1)

  local rawSettingValue = command.args.range
  local i, j = string.find(rawSettingValue, "0")
  local settingValue = string.sub(rawSettingValue, 0, i-1)
  deviceForPort[xtalkport]:emit_event(presenceSensorNexmosphereRangeOfInterest.range(tonumber(rawSettingValue)))
  stable_delay()
  udp_client:sendto("X" .. xtalkport .. "S[6:".. settingValue .."]", controllerIP, controllerPort)
  log.info("X" .. xtalkport .. "S[6:".. settingValue .."] setting send to UDP controller")
  storedSettingPresenceRangeOfInterest[xtalkport] = settingValue
end


function refresh_handler(driver, device, command)
  log.debug("refresh_handler")
  -- NEO outputs are not X-talk sensors and are not handled by initiateSensors
  local n = neo_output_index(device)
  if n ~= nil then
    refresh_neo_output(n)
    return
  end
  initiateSensors(driver, device)
end


-- create the driver object
nexmoDriver = Driver("NexmoSensors", {
  discovery = discovery.handle_discovery,
  lifecycle_handlers = {
    added = device_added,
    init = device_init,
    removed = device_removed,
    infoChanged = prefs_update
  },
  capability_handlers = {
    [xtalk["001"].ID] = {
      [xtalk["001"].commands.setDevice.NAME] = handler_xtalk
    },
    [xtalk["002"].ID] = {
      [xtalk["002"].commands.setDevice.NAME] = handler_xtalk
    },
    [xtalk["003"].ID] = {
      [xtalk["003"].commands.setDevice.NAME] = handler_xtalk
    },
    [xtalk["004"].ID] = {
      [xtalk["004"].commands.setDevice.NAME] = handler_xtalk
    },
    [xtalk["005"].ID] = {
      [xtalk["005"].commands.setDevice.NAME] = handler_xtalk
    },
    [xtalk["006"].ID] = {
      [xtalk["006"].commands.setDevice.NAME] = handler_xtalk
    },
    [xtalk["007"].ID] = {
      [xtalk["007"].commands.setDevice.NAME] = handler_xtalk
    },
    [xtalk["008"].ID] = {
      [xtalk["008"].commands.setDevice.NAME] = handler_xtalk
    },

    [neoSelect.ID] = {
      [neoSelect.commands.setDevice.NAME] = handler_neo
    },
    [neoSwitch.ID] = {
      [neoSwitch.commands.on.NAME] = handler_switch_on,
      [neoSwitch.commands.off.NAME] = handler_switch_off,
    },

    [genericSensorNexmosphereOutputMode.ID] = {
      [genericSensorNexmosphereOutputMode.commands.setMode.NAME] = set_Mode_handler
      },
    [presenceSensorNexmosphereChangeForTrigger.ID] = {
      [presenceSensorNexmosphereChangeForTrigger.commands.setChange.NAME] = set_Change_handler_presence
      },
    [ambientLightSensorNexmosphereChangeForTrigger.ID] = {
      [ambientLightSensorNexmosphereChangeForTrigger.commands.setChange.NAME] = set_Change_handler_ambient
      },
    [presenceSensorNexmosphereRangeOfInterest.ID] = {
      [presenceSensorNexmosphereRangeOfInterest.commands.setRange.NAME] = set_Range_handler_presence
      },
    [genericSensorNexmosphereRefresh.ID] = {
      [genericSensorNexmosphereRefresh.commands.refresh.NAME] = refresh_handler
      }
  }
})

-- run the driver
nexmoDriver:run()