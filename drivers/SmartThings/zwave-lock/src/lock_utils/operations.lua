-- Copyright 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

-- At most one operation on the lock's user code slots is pending at a time. An operation is a write to one slot (or
-- to every slot) that the lock confirms later, by a report or a notification about that slot.
--
-- Everything that depends on which command is pending lives in OPERATIONS below: the slot state that confirms it,
-- the command results it emits, and the table changes it makes once confirmed. Handlers only translate what the lock
-- said into code_set, code_cleared, all_codes_cleared or resolve. Sub-drivers do the same, and never emit a command
-- result or finish an operation themselves.

local capabilities = require "st.capabilities"
local consts       = require "lock_utils.constants"
local lock_utils   = require "lock_utils.utils"
local tables       = require "lock_utils.tables"
--- @type st.zwave.CommandClass.UserCode
local UserCode     = (require "st.zwave.CommandClass.UserCode")({ version = 1 })

local SUCCESS = consts.COMMAND_RESULT.SUCCESS
local FAILURE = consts.COMMAND_RESULT.FAILURE

local operations = {}

-- the operation in progress: { command, args, slot, busy_since, token }
operations.PENDING_OPERATION = "pendingOperation"
-- How long a busy state lasts before it is considered stale.
operations.BUSY_TIMEOUT = 10
-- How long to wait for the report answering a probe.
operations.PROBE_TIMEOUT = 3
-- How many probes an operation sends before it is failed.
operations.PROBE_ATTEMPTS = 1

-- What the lock reported about the slot of the pending operation.
operations.OCCUPIED  = "occupied"
operations.AVAILABLE = "available"
operations.DUPLICATE = "duplicate"


-- [[ COMMAND RESULTS ]] --

-- One command result an operation emits. Once the lock confirms the operation, apply(device, args) makes its change
-- to the tables and returns the status and additional info of the result.
local function result(capability, command_name, apply)
  return { capability = capability, command_name = command_name, apply = apply }
end

local function credential_info(status, args, user_index)
  if status ~= SUCCESS then return nil end
  return { userIndex = user_index or args.userIndex, credentialIndex = args.credentialIndex }
end

local ADD_CREDENTIAL = result(capabilities.lockCredentials, consts.LOCK_CREDENTIALS.ADD, function(device, args)
  local status, user_index = lock_utils.add_commanded_credential(device, args)
  return status, credential_info(status, args, user_index)
end)

local UPDATE_CREDENTIAL = result(capabilities.lockCredentials, consts.LOCK_CREDENTIALS.UPDATE, function(device, args)
  local status, user_index = lock_utils.update_commanded_credential(device, args)
  return status, credential_info(status, args, user_index)
end)

local DELETE_CREDENTIAL = result(capabilities.lockCredentials, consts.LOCK_CREDENTIALS.DELETE, function(device, args)
  local status = tables.delete_entry(device, "credentials", args.credentialIndex)
  return status, credential_info(status, args)
end)

local DELETE_USER = result(capabilities.lockUsers, consts.LOCK_USERS.DELETE, function(device, args)
  local status = tables.delete_entry(device, "users", args.userIndex)
  return status, status == SUCCESS and { userIndex = args.userIndex } or nil
end)

-- The programming code is outside the lock's user code slots, so a clear of every slot keeps it.
local DELETE_ALL_CREDENTIALS = result(capabilities.lockCredentials, consts.LOCK_CREDENTIALS.DELETE_ALL, function(device)
  -- with nothing to clear, the table is left alone so no event is emitted for no change
  if lock_utils.first_clearable_credential_index(device) ~= nil then
    lock_utils.delete_all_non_programming_entries(device, "credentials")
  end
  return SUCCESS
end)

local DELETE_ALL_USERS = result(capabilities.lockUsers, consts.LOCK_USERS.DELETE_ALL, function(device)
  lock_utils.delete_all_non_programming_entries(device, "users")
  return SUCCESS
end)


-- [[ OPERATIONS ]] --

-- expects:         the state of the slot that confirms the operation. The opposite state contradicts it.
-- results:         the command results it emits, in order. A user command that also removes credentials emits the
--                  credential result too, so deleteUser is deleteCredential plus the removal of the user.
-- clears_all:      true if it clears every slot. Its slot is one recorded credential that stands for all of them.
-- on_contradicted: called with the slot when the lock contradicts the operation, before the failure is emitted.
local OPERATIONS = {
  [consts.LOCK_CREDENTIALS.ADD] = {
    expects = operations.OCCUPIED,
    results = { ADD_CREDENTIAL },
  },
  [consts.LOCK_CREDENTIALS.UPDATE] = {
    expects = operations.OCCUPIED,
    results = { UPDATE_CREDENTIAL },
    -- the code is gone from the lock, so the tables drop it too
    on_contradicted = lock_utils.forget_reported_credential,
  },
  [consts.LOCK_CREDENTIALS.DELETE] = {
    expects = operations.AVAILABLE,
    results = { DELETE_CREDENTIAL },
  },
  [consts.LOCK_USERS.DELETE] = {
    expects = operations.AVAILABLE,
    results = { DELETE_USER, DELETE_CREDENTIAL },
  },
  [consts.LOCK_CREDENTIALS.DELETE_ALL] = {
    expects = operations.AVAILABLE,
    clears_all = true,
    results = { DELETE_ALL_CREDENTIALS },
  },
  [consts.LOCK_USERS.DELETE_ALL] = {
    expects = operations.AVAILABLE,
    clears_all = true,
    results = { DELETE_ALL_USERS, DELETE_ALL_CREDENTIALS },
  },
  -- consts.SYNC.CODES_FROM_LOCK is an operation too, so it holds the device busy and its Get is resent, but it has no
  -- results: lock_utils.code_sync handles its reports.
}


-- [[ PENDING OPERATION ]] --

-- The pending operation: { command, args, slot, busy_since, token }, or nil when idle.
function operations.pending(device)
  return device:get_field(operations.PENDING_OPERATION)
end

function operations.pending_command(device)
  local pending = operations.pending(device)
  return pending and pending.command
end

-- End the pending operation without a result.
function operations.finish(device)
  device:set_field(operations.PENDING_OPERATION, nil)
end

-- Read the slot of the pending operation back from the lock. Its report is handled like any other.
function operations.probe(device)
  local pending = operations.pending(device)
  if pending == nil or pending.slot == nil then return end
  device:send(UserCode:Get({ user_identifier = pending.slot }))
end

-- If the lock has not confirmed the operation by BUSY_TIMEOUT, read its slot back, and wait PROBE_TIMEOUT for the
-- answer. With no answer, the operation ends without a result: a lost answer is not a failure.
local function arm_deadline(device, token, attempt)
  local delay = attempt == 1 and operations.BUSY_TIMEOUT or operations.PROBE_TIMEOUT
  device.thread:call_with_delay(delay, function()
    local pending = operations.pending(device)
    if pending == nil or pending.token ~= token then return end
    if attempt > operations.PROBE_ATTEMPTS then
      device.log.warn_with({ hub_logs = true }, string.format(
        "no answer to the probe for %s of slot %s, clearing it", pending.command, pending.slot))
      operations.finish(device)
      return
    end
    pending.busy_since = os.time()
    device:set_field(operations.PENDING_OPERATION, pending)
    operations.probe(device)
    arm_deadline(device, token, attempt + 1)
  end)
end

-- The token identifies one operation, so a deadline armed for an earlier operation never acts on a later one.
local next_token = 0

-- Start an operation. Call before sending its command to the lock.
--- @param slot integer|nil the slot whose state confirms the operation. With none, the operation has no deadline.
function operations.start(device, command, args, slot)
  next_token = next_token + 1
  device:set_field(operations.PENDING_OPERATION, {
    command = command,
    args = args or {},
    slot = slot,
    busy_since = os.time(),
    token = next_token,
  })
  if slot ~= nil then
    arm_deadline(device, next_token, 1)
  end
end

-- True if an operation is pending. One older than BUSY_TIMEOUT that its deadline did not end is cleared without a
-- result.
function operations.is_busy(device)
  local pending = operations.pending(device)
  if pending == nil then return false end
  if os.time() - pending.busy_since > operations.BUSY_TIMEOUT then
    device.log.warn_with({ hub_logs = true }, string.format("operation %s is stale, clearing it", pending.command))
    operations.finish(device)
    return false
  end
  return true
end


-- [[ RESOLUTION ]] --

-- End the pending operation and emit its results. On success each result applies its change first.
local function conclude(device, pending, operation, status)
  operations.finish(device)
  if status == FAILURE and operation.on_contradicted then
    operation.on_contradicted(device, pending.slot)
  end
  local emitted = {}
  for i, r in ipairs(operation.results) do
    if status == SUCCESS then
      emitted[i] = { r.apply(device, pending.args) }
    else
      emitted[i] = { status }
    end
  end
  for i, r in ipairs(operation.results) do
    lock_utils.emit_command_result(device, r.capability, r.command_name, emitted[i][1], emitted[i][2])
  end
end

-- Apply what the lock reported about a slot to the pending operation. A nil slot is a report that names no slot,
-- which can only be about an operation on a single slot.
-- Returns true if the report concerned the pending operation, which is then ended with its results.
function operations.resolve(device, slot, observed)
  local pending = operations.pending(device)
  local operation = pending and OPERATIONS[pending.command]
  if operation == nil then return false end
  if slot == nil then
    if operation.clears_all then return false end
  elseif slot ~= pending.slot then
    return false
  end

  if observed == operations.DUPLICATE then
    -- only a write of a code can be refused as a duplicate
    if operation.expects ~= operations.OCCUPIED then return false end
    conclude(device, pending, operation, consts.COMMAND_RESULT.DUPLICATE)
  else
    conclude(device, pending, operation, observed == operation.expects and SUCCESS or FAILURE)
  end
  return true
end

-- The lock cleared every user code slot. Returns true if that confirmed the pending operation.
function operations.resolve_all_cleared(device)
  local pending = operations.pending(device)
  local operation = pending and OPERATIONS[pending.command]
  if operation == nil or not operation.clears_all then return false end
  conclude(device, pending, operation, SUCCESS)
  return true
end


-- [[ REPORTS FROM THE LOCK ]] --
-- What the lock said about its slots either settles the pending operation or, if it does not concern it, is a change
-- made at the lock that the tables follow.

function operations.code_set(device, slot)
  if not operations.resolve(device, slot, operations.OCCUPIED) then
    lock_utils.add_reported_credential(device, slot)
  end
end

function operations.code_cleared(device, slot)
  if not operations.resolve(device, slot, operations.AVAILABLE) then
    lock_utils.forget_reported_credential(device, slot)
  end
end

function operations.all_codes_cleared(device)
  if not operations.resolve_all_cleared(device) then
    -- Deleting all user codes does not affect the programming code.
    lock_utils.delete_all_non_programming_entries(device, "credentials")
    lock_utils.delete_all_non_programming_entries(device, "users")
  end
end

return operations
