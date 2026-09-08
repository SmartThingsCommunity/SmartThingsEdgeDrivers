-- Copyright 2026 SmartThings, Inc.
-- Licensed under the Apache License, Version 2.0

local UpdateMetadataRequest = {}
UpdateMetadataRequest.__index = UpdateMetadataRequest

function UpdateMetadataRequest.init()
  local update_metadata_request = setmetatable({}, UpdateMetadataRequest)
  update_metadata_request.profile = nil
  update_metadata_request.enabled_components = {} -- ordered list of { component_id, capability_ids }
  return update_metadata_request
end

function UpdateMetadataRequest:add_capabilities_to_component(component_id, capability_ids)
  local component
  for _, existing in ipairs(self.enabled_components) do
    if existing[1] == component_id then
      component = existing
      break
    end
  end
  if not component then
    component = { component_id, {} }
    table.insert(self.enabled_components, component)
  end
  for _, capability_id in ipairs(capability_ids) do
    table.insert(component[2], capability_id)
  end
  return self
end

function UpdateMetadataRequest:add_profile(profile)
  self.profile = profile
  return self
end

function UpdateMetadataRequest:format_request()
  local formatted_request = {
    profile = self.profile,
    -- Since try_update_metadata counts an empty list as a populated field, sending one
    -- here would attach a meaningless instruction to every static profile update.
    optional_component_capabilities = #self.enabled_components > 0 and self.enabled_components or nil
  }
  return formatted_request
end

return UpdateMetadataRequest
