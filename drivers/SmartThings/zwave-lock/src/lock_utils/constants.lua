-- Copyright 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

local lock_constants = {}

lock_constants.DRIVER_STATE = {
  PENDING_OPERATION = "pendingOperation", -- data for operation in progress; includes { command, args, busy_since, token }
  SLGA_MIGRATED = "slgaMigrated",
}

lock_constants.SYNC = {
  CODES_FROM_LOCK = "syncCodesFromLock",
  CODE_INDEX = "syncCodeIndex", -- persisted until codesSynced is set
  CODE_INDEX_VERSION = "syncCodeIndexVersion", -- persisted; the CODES_SYNC_VERSION under which CODE_INDEX was started
  CONSECUTIVE_UNOCCUPIED_CODES = "consecutiveUnoccupiedCodes",
  CODES_SYNCED = "codesSynced", -- persisted; holds the CODES_SYNC_VERSION of the last completed code sync
  CODES_SYNC_VERSION = 1, -- bump to force every device to re-sync its codes (a mismatch with codesSynced triggers it; with syncCodeIndexVersion, restarts from the first index)
}

lock_constants.PROGRAMMING_USER = {
  -- The lockUsers userType for the programming code.
  USER_TYPE = "programmingUser",
  DEFAULT_NAME = "Programming Code",
}

lock_constants.COMMAND_RESULT = {
  SUCCESS = "success",
  FAILURE = "failure",
  DUPLICATE = "duplicate",
  OCCUPIED = "occupied",
  INVALID_COMMAND = "invalidCommand",
  RESOURCE_EXHAUSTED = "resourceExhausted",
  BUSY = "busy"
}

lock_constants.LOCK_CREDENTIALS = {
  ADD = "addCredential",
  UPDATE = "updateCredential",
  DELETE = "deleteCredential",
  DELETE_ALL = "deleteAllCredentials"
}

lock_constants.LOCK_USERS = {
  ADD = "addUser",
  UPDATE = "updateUser",
  DELETE = "deleteUser",
  DELETE_ALL = "deleteAllUsers"
}

lock_constants.CRED_TYPE_PIN = "pin"
-- User Code Command Class has no capabilities report for PIN length, so
-- the zwave spec fixes pin length to 4-10 digits
lock_constants.DEFAULT_MIN_PIN_LENGTH = 4
lock_constants.DEFAULT_MAX_PIN_LENGTH = 10
lock_constants.DELAY_LOCK_EVENT = "_delay_lock_event"
lock_constants.DELAY_LOCK_EVENT_TIMER = "_delay_lock_event_timer"
lock_constants.MAX_DELAY = 10
-- How long a busy state lasts before it is considered stale.
lock_constants.BUSY_TIMEOUT = 10
-- How long to wait for the report answering a probe.
lock_constants.PROBE_TIMEOUT = 3
-- How many probes an operation sends before it is failed.
lock_constants.PROBE_ATTEMPTS = 1

return lock_constants
