-- Copyright 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

local data_types = require "st.matter.data_types"
local TLVParser = require "st.matter.TLV.TLVParser"

local SetWeekDaySchedule = {}

SetWeekDaySchedule.NAME = "SetWeekDaySchedule"
SetWeekDaySchedule.ID = 0x000B
SetWeekDaySchedule.field_defs = {
  {
    name = "week_day_index",
    field_id = 0,
    is_nullable = false,
    is_optional = false,
    data_type = require "st.matter.data_types.Uint8",
  },
  {
    name = "user_index",
    field_id = 1,
    is_nullable = false,
    is_optional = false,
    data_type = require "st.matter.data_types.Uint16",
  },
  {
    name = "days_mask",
    field_id = 2,
    is_nullable = false,
    is_optional = false,
    data_type = require "DoorLock.types.DaysMaskMap",
  },
  {
    name = "start_hour",
    field_id = 3,
    is_nullable = false,
    is_optional = false,
    data_type = require "st.matter.data_types.Uint8",
  },
  {
    name = "start_minute",
    field_id = 4,
    is_nullable = false,
    is_optional = false,
    data_type = require "st.matter.data_types.Uint8",
  },
  {
    name = "end_hour",
    field_id = 5,
    is_nullable = false,
    is_optional = false,
    data_type = require "st.matter.data_types.Uint8",
  },
  {
    name = "end_minute",
    field_id = 6,
    is_nullable = false,
    is_optional = false,
    data_type = require "st.matter.data_types.Uint8",
  },
}

function SetWeekDaySchedule:build_test_command_response(device, endpoint_id, status)
  return self._cluster:build_test_command_response(
    device,
    endpoint_id,
    self._cluster.ID,
    self.ID,
    nil,
    status
  )
end

function SetWeekDaySchedule:init(device, endpoint_id, week_day_index, user_index, days_mask, start_hour, start_minute, end_hour, end_minute)
  local out = {}
  local args = {week_day_index, user_index, days_mask, start_hour, start_minute, end_hour, end_minute}
  if #args > #self.field_defs then
    error(self.NAME .. " received too many arguments")
  end
  for i,v in ipairs(self.field_defs) do
    if v.is_optional and args[i] == nil then
      out[v.name] = nil
    elseif v.is_nullable and args[i] == nil then
      out[v.name] = data_types.validate_or_build_type(args[i], data_types.Null, v.name)
      out[v.name].field_id = v.field_id
    elseif not v.is_optional and args[i] == nil then
      out[v.name] = data_types.validate_or_build_type(v.default, v.data_type, v.name)
      out[v.name].field_id = v.field_id
    else
      out[v.name] = data_types.validate_or_build_type(args[i], v.data_type, v.name)
      out[v.name].field_id = v.field_id
    end
  end
  setmetatable(out, {
    __index = SetWeekDaySchedule,
    __tostring = SetWeekDaySchedule.pretty_print
  })
  return self._cluster:build_cluster_command(
    device,
    out,
    endpoint_id,
    self._cluster.ID,
    self.ID
  )
end

function SetWeekDaySchedule:augment_type(base_type_obj)
  local elems = {}
  for _, v in ipairs(base_type_obj.elements or {}) do
    for _, field_def in ipairs(self.field_defs) do
      if field_def.field_id == v.field_id and
         field_def.is_nullable and
         (v.value == nil and v.elements == nil) then
        elems[field_def.name] = data_types.validate_or_build_type(v, data_types.Null, field_def.field_name)
      elseif field_def.field_id == v.field_id and not
        (field_def.is_optional and v.value == nil) then
        elems[field_def.name] = data_types.validate_or_build_type(v, field_def.data_type, field_def.field_name)
        if field_def.element_type ~= nil then
          for i, e in ipairs(elems[field_def.name].elements or {}) do
            elems[field_def.name].elements[i] = data_types.validate_or_build_type(e, field_def.element_type)
          end
        end
      end
    end
  end
  base_type_obj.elements = elems
end

function SetWeekDaySchedule:deserialize(tlv_buf)
  local data = TLVParser.decode_tlv(tlv_buf)
  self:augment_type(data)
  return data
end

function SetWeekDaySchedule:set_parent_cluster(cluster)
  self._cluster = cluster
  return self
end

setmetatable(SetWeekDaySchedule, {__call = SetWeekDaySchedule.init})

return SetWeekDaySchedule
