-- Noctalia's JSON bridge drops null fields and cannot distinguish [] from {}.
-- Tag arrays and null in editable documents so existing Niri arguments round-trip.
local M = {}
local arrayTag = {}
local numberTag = {}
M.null = table.freeze({})

function M.array(values)
  return setmetatable(values or {}, arrayTag)
end

function M.isArray(value)
  return type(value) == "table" and getmetatable(value) == arrayTag
end

function M.isObject(value)
  return type(value) == "table" and value ~= M.null and getmetatable(value) == nil
end

function M.decode(source)
  local _, errorMessage = noctalia.json.decode(source)
  if errorMessage then
    return nil, errorMessage
  end
  local index = 1

  local function whitespace()
    local _, last = string.find(source, "^%s*", index)
    index = last + 1
  end

  local function readString()
    local first = index
    index += 1
    while index <= #source do
      local byte = string.byte(source, index)
      index += 1
      if byte == 34 then
        break
      elseif byte == 92 then
        index += 1
      end
    end
    return noctalia.json.decode(string.sub(source, first, index - 1))
  end

  local function read()
    whitespace()
    local char = string.sub(source, index, index)
    if char == '"' then
      return readString()
    elseif char == "{" or char == "[" then
      local isArray = char == "["
      local result = if isArray then M.array() else {}
      local closing = if isArray then "]" else "}"
      index += 1
      whitespace()
      while string.sub(source, index, index) ~= closing do
        if isArray then
          table.insert(result, read())
        else
          local key = readString()
          whitespace()
          index += 1 -- colon
          result[key] = read()
        end
        whitespace()
        if string.sub(source, index, index) == "," then
          index += 1
          whitespace()
        end
      end
      index += 1
      return result
    end

    local first, last = string.find(source, "^[^,%]}%s]+", index)
    local scalar = string.sub(source, first, last)
    index = last + 1
    if scalar == "null" then
      return M.null
    end
    local number = tonumber(scalar)
    if number then
      -- Keep the exact lexeme for identifiers that cannot fit a Luau double.
      if math.abs(number) >= 9007199254740992 then
        return setmetatable({ text = scalar }, numberTag)
      end
      return number
    end
    return scalar == "true"
  end
  return read()
end

function M.encode(value)
  if value == M.null then
    return "null"
  end
  if type(value) ~= "table" then
    return assert(noctalia.json.encode(value))
  end
  if getmetatable(value) == numberTag then
    return value.text
  end
  local items = {}
  if M.isArray(value) then
    for _, item in ipairs(value) do
      table.insert(items, M.encode(item))
    end
    return "[" .. table.concat(items, ",") .. "]"
  end
  for key, item in pairs(value) do
    table.insert(items, assert(noctalia.json.encode(key)) .. ":" .. M.encode(item))
  end
  table.sort(items)
  return "{" .. table.concat(items, ",") .. "}"
end

function M.copy(value)
  if type(value) ~= "table" or value == M.null then
    return value
  end
  local copied = setmetatable({}, getmetatable(value))
  for key, item in pairs(value) do
    copied[key] = M.copy(item)
  end
  return copied
end

return M
